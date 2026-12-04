import 'dart:async';
import 'dart:io' show stderr;
import 'dart:math';

import 'package:brilliant_reglas/brilliant_reglas.dart' show nivelPorNumero;

import '../app.dart' show Usuario;
import '../elo.dart' show eloInicialVisible;
import 'partida.dart';
import 'protocolo.dart';
import 'sala.dart';

/// Lo que el lobby necesita de una conexión. Así la lógica no depende de
/// WebSocket y se puede probar sola.
abstract class Conexion {
  void enviar(Map<String, Object?> mensaje);
  void cerrar(int codigo, String razon);
}

class ConfigMultijugador {
  final int minJugadores;
  final int maxJugadores;

  /// Tiempo que se guarda el lugar de un jugador desconectado antes de
  /// sacarlo de la sala (estando en el lobby).
  final Duration graciaReconexion;

  /// Tiempo para volver cuando la desconexión pasa en plena partida. Es más
  /// corto: los demás esperan sin jugar mientras tanto. Si no vuelve, pierde
  /// (abandono) y ya no puede volver a entrar a esa sala.
  final Duration graciaReconexionPartida;

  /// Tiempo para mandar el mensaje `auth` después de conectarse.
  final Duration tiempoAuth;

  /// Cada cuánto se manda un ping de WebSocket. Si el otro lado no
  /// responde, la conexión se da por perdida (detecta Wi-Fi caído, app
  /// cerrada a la fuerza, etc.).
  final Duration intervaloPing;

  final int maxBytesMensaje;
  final int maxMensajesPorSegundo;

  /// Tiempos y límite de rondas de cada partida.
  final ConfigPartida partida;

  const ConfigMultijugador({
    this.minJugadores = 2,
    this.maxJugadores = 6,
    this.graciaReconexion = const Duration(seconds: 30),
    this.graciaReconexionPartida = const Duration(seconds: 10),
    this.tiempoAuth = const Duration(seconds: 10),
    this.intervaloPing = const Duration(seconds: 15),
    this.maxBytesMensaje = 4096,
    this.maxMensajesPorSegundo = 20,
    this.partida = const ConfigPartida(),
  });

  factory ConfigMultijugador.desdeEnv(Map<String, String> env) {
    int valor(String clave, int porDefecto) {
      final n = int.tryParse(env[clave] ?? '');
      return n != null && n > 0 ? n : porDefecto;
    }

    /// Duración opcional: sin la variable (o con 0) no hay reloj.
    Duration? segundos(String clave) {
      final n = int.tryParse(env[clave] ?? '');
      return n != null && n > 0 ? Duration(seconds: n) : null;
    }

    return ConfigMultijugador(
      graciaReconexion: Duration(seconds: valor('RECONNECT_GRACE_SECONDS', 30)),
      graciaReconexionPartida:
          Duration(seconds: valor('RECONNECT_GRACE_GAME_SECONDS', 10)),
      partida: ConfigPartida(
        // Con lo que empiezan las salas nuevas: sin reloj salvo que se
        // pidan segundos por entorno. El anfitrión de cada sala lo cambia
        // con `elegir_tiempo`.
        tiempoIniciales: segundos('INITIAL_VALUES_SECONDS'),
        tiempoTurno: segundos('TURN_SECONDS'),
        maxRondas: valor('MAX_ROUNDS', 100),
      ),
    );
  }
}

/// Salas y jugadores conectados. Toda la lógica del lobby vive aquí:
/// crear sala, unirse con código, elegir mapa, listo, salir, desconexiones.
/// Cuando todos están listos crea la [Partida] y le pasa los mensajes de juego.
class Lobby {
  final ConfigMultijugador config;
  final Random _random;
  final _salas = <String, Sala>{};
  final _salaDe = <String, Sala>{}; // userId -> sala
  final _conexionDe = <String, Conexion>{}; // userId -> conexión activa
  final _usuarioDe = Map<Conexion, Usuario>.identity();

  /// Rating ELO de una cuenta, ya redondeado a lo que se le enseña. Lo pone
  /// el servidor al arrancar, igual que [alTerminarPartida]: el lobby no
  /// sabe de base de datos. Si no hay nadie que lo conteste, todos salen con
  /// el rating inicial, que es lo que vale una cuenta sin partidas.
  int Function(String userId)? eloDe;

  /// Rating de [userId] para mostrar, o el inicial si todavía no se sabe.
  ///
  /// Va dentro de un try porque consultarlo toca la base de datos y eso
  /// puede fallar por motivos que no son culpa de nadie (disco, base
  /// bloqueada). Quedarse sin el rating de un jugador solo afecta a lo que
  /// se ve; no poder entrar a una sala, sí.
  int _elo(String userId) {
    try {
      return eloDe?.call(userId) ?? eloInicialVisible;
    } catch (e) {
      stderr.writeln('No se pudo leer el ELO de $userId: $e');
      return eloInicialVisible;
    }
  }

  /// Se llama al terminar una partida que cuenta para el ranking, con la
  /// partida ya cerrada y la sala ya devuelta al lobby. Devuelve cómo quedó
  /// el ELO de cada jugador, para avisar a los que siguen en la sala.
  ///
  /// El lobby no sabe de base de datos: esto lo pone el servidor al
  /// arrancar. Si no hay nadie escuchando, se juega igual y sin ranking.
  List<Map<String, Object?>>? Function(Partida partida)? alTerminarPartida;

  Lobby({this.config = const ConfigMultijugador(), Random? random})
    : _random = random ?? Random.secure();

  int get cantidadSalas => _salas.length;
  Sala? sala(String codigo) => _salas[codigo];
  Sala? salaDe(String userId) => _salaDe[userId];

  // ---------------------------------------------------------------------------
  // Conexiones
  // ---------------------------------------------------------------------------

  /// Un usuario se autenticó en [c]. Si ya tenía otra conexión, la vieja se
  /// cierra. Si estaba en una sala (se había caído), vuelve a ella.
  void conectar(Usuario u, Conexion c) {
    final vieja = _conexionDe[u.id];
    if (vieja != null && !identical(vieja, c)) {
      _usuarioDe.remove(vieja);
      vieja.enviar(mensajeError(
        'sesion_reemplazada',
        'Se abrió tu cuenta en otra conexión.',
      ));
      vieja.cerrar(CodigoCierre.sesionReemplazada, 'sesion_reemplazada');
    }
    _conexionDe[u.id] = c;
    _usuarioDe[c] = u;

    final sala = _salaDe[u.id];
    final j = sala?.jugador(u.id);
    c.enviar({
      'tipo': 'autenticado',
      // Con el ELO: así la app puede mostrar el rating de uno mismo desde
      // que entra, sin tener que pedirlo aparte ni esperar a una partida.
      'user': {'id': u.id, 'nametag': u.nametag, 'elo': _elo(u.id)},
      'sala': sala?.toJson(),
    });
    if (sala != null && j != null && !j.conectado) {
      j.conectado = true;
      j.temporizadorSalida?.cancel();
      j.temporizadorSalida = null;
      _difundir(sala, evento: {'tipo': 'reconectado', 'nametag': j.nametag});
      sala.partida?.cambiarConexion(u.id, true);
    }
    // Si hay partida en curso, se le manda el estado completo para seguir
    // donde iba (su tablero, los dados de la ronda y si ya jugó).
    final partida = sala?.partida;
    if (partida != null) c.enviar({'tipo': 'partida', 'partida': partida.toJson()});
  }

  /// La conexión [c] se cerró (o se perdió). Si su dueño estaba en una sala,
  /// se le guarda el lugar durante [ConfigMultijugador.graciaReconexion].
  void desconectar(Conexion c) {
    final u = _usuarioDe.remove(c);
    if (u == null || !identical(_conexionDe[u.id], c)) return; // ya reemplazada
    _conexionDe.remove(u.id);

    final sala = _salaDe[u.id];
    final j = sala?.jugador(u.id);
    if (sala == null || j == null) return;

    j.conectado = false;
    j.listo = false; // nadie empieza con un jugador caído
    // En plena partida la gracia es más corta: los demás lo están esperando.
    final enPartida = sala.partida?.jugador(u.id)?.activo ?? false;
    final gracia = enPartida ? config.graciaReconexionPartida : config.graciaReconexion;
    j.temporizadorSalida?.cancel();
    j.temporizadorSalida = Timer(gracia, () {
      if (!j.conectado && identical(_salaDe[u.id], sala)) {
        if (sala.partida?.jugador(u.id)?.activo ?? false) {
          // No volvió a tiempo en plena partida: pierde y no puede volver a
          // entrar mientras esa partida siga (el veto se levanta al
          // terminarla, así que sí puede jugar la siguiente de la sala).
          sala.vetados.add(u.id);
        }
        sala.partida?.abandonar(u.id); // en partida: cuenta como abandono
        _quitar(sala, j, motivo: 'abandono');
      }
    });
    _difundir(sala, evento: {
      'tipo': 'desconectado',
      'nametag': j.nametag,
      'graciaSegundos': gracia.inSeconds,
    });
    sala.partida?.cambiarConexion(u.id, false, graciaSegundos: gracia.inSeconds);
  }

  /// Procesa un mensaje del cliente. Los errores de negocio se le contestan
  /// solo a él como `{"tipo":"error"}`; la conexión sigue abierta.
  void manejar(Conexion c, Map<String, Object?> msg) {
    final u = _usuarioDe[c];
    if (u == null) return;
    final tipo = msg['tipo'];
    try {
      switch (tipo) {
        case 'crear_sala':
          _crearSala(u, c, _nivel(msg));
        case 'unirse':
          // Basta el código: se juega el mapa de la sala (si manda "nivel", se ignora).
          _unirse(u, c, _codigo(msg));
        case 'elegir_mapa':
          _elegirMapa(u, _nivel(msg));
        case 'elegir_tiempo':
          _elegirTiempo(u, _segundosTurno(msg));
        case 'elegir_max':
          _elegirMaxJugadores(u, _maxJugadores(msg));
        case 'listo':
          final v = msg['listo'];
          if (v is! bool) throw ErrorProtocolo('mensaje_invalido', 'Falta "listo" (true o false).');
          _listo(u, v);
        case 'salir':
          _salir(u, c);
        case 'ping':
          c.enviar({'tipo': 'pong'});
        case 'iniciales' || 'jugada' || 'pasar' || 'conceder':
          final partida = _salaDe[u.id]?.partida;
          if (partida == null) {
            throw ErrorProtocolo('sin_partida', 'No hay una partida en curso.');
          }
          partida.manejar(u.id, tipo as String, msg);
        default:
          throw ErrorProtocolo('mensaje_desconocido', 'Tipo de mensaje desconocido.');
      }
    } on ErrorProtocolo catch (e) {
      c.enviar(mensajeError(e.code, e.message, en: tipo is String ? tipo : null));
    }
  }

  /// Cierra todo (al apagar el servidor).
  void cerrar() {
    for (final s in _salas.values) {
      s.partida?.cancelar();
      for (final j in s.jugadores) {
        j.temporizadorSalida?.cancel();
      }
    }
    for (final c in _conexionDe.values.toList()) {
      c.cerrar(CodigoCierre.apagando, 'apagando');
    }
    _salas.clear();
    _salaDe.clear();
    _conexionDe.clear();
    _usuarioDe.clear();
  }

  // ---------------------------------------------------------------------------
  // Acciones
  // ---------------------------------------------------------------------------

  void _crearSala(Usuario u, Conexion c, int nivel) {
    if (_salaDe.containsKey(u.id)) {
      throw ErrorProtocolo('ya_en_sala', 'Ya estás en una sala. Sal de ella primero.');
    }
    final sala = Sala(
      codigo: _nuevoCodigo(),
      minJugadores: config.minJugadores,
      maxJugadores: config.maxJugadores,
      // Con lo que diga el entorno (normalmente sin reloj); el anfitrión lo
      // cambia desde la sala.
      segundosTurno: config.partida.tiempoTurno?.inSeconds ?? 0,
    );
    sala.jugadores.add(JugadorSala(u, nivel, elo: _elo(u.id)));
    _salas[sala.codigo] = sala;
    _salaDe[u.id] = sala;
    _difundir(sala, evento: {'tipo': 'creada', 'nametag': u.nametag});
  }

  /// Todos los de la sala juegan el mismo mapa: el que eligió el anfitrión.
  void _unirse(Usuario u, Conexion c, String codigo) {
    final actual = _salaDe[u.id];
    if (actual != null) {
      if (actual.codigo == codigo) {
        c.enviar({'tipo': 'sala', 'sala': actual.toJson()}); // reintento: no pasa nada
        return;
      }
      throw ErrorProtocolo('ya_en_sala', 'Ya estás en una sala. Sal de ella primero.');
    }
    final sala = _salas[codigo];
    if (sala == null) {
      throw ErrorProtocolo('sala_no_encontrada', 'No existe una sala con ese código.');
    }
    // Solo mientras siga la partida que abandonó: al terminar puede volver.
    if (sala.vetados.contains(u.id)) {
      throw ErrorProtocolo(
        'vetado',
        'Abandonaste esta partida: puedes volver a entrar cuando termine.',
      );
    }
    if (sala.estado != EstadoSala.lobby) {
      throw ErrorProtocolo('partida_en_curso', 'Esa partida ya empezó.');
    }
    if (sala.llena) {
      throw ErrorProtocolo('sala_llena', 'La sala ya tiene ${sala.maxJugadores} jugadores.');
    }
    sala.jugadores.add(JugadorSala(u, sala.nivel, elo: _elo(u.id)));
    _salaDe[u.id] = sala;
    _difundir(sala, evento: {'tipo': 'unido', 'nametag': u.nametag});
  }

  /// Solo el anfitrión (el primero de la sala) cambia el mapa, y cambia para
  /// todos: como es otra partida, todos tienen que volver a dar "listo".
  void _elegirMapa(Usuario u, int nivel) {
    final (sala, j) = _enLobby(u);
    if (!identical(j, sala.jugadores.first)) {
      throw ErrorProtocolo('solo_anfitrion', 'Solo quien creó la sala puede cambiar el mapa.');
    }
    if (sala.nivel == nivel) return;
    for (final otro in sala.jugadores) {
      otro
        ..nivel = nivel
        ..listo = false;
    }
    _difundir(sala);
  }

  /// Solo el anfitrión elige cuánta gente cabe en la sala.
  ///
  /// No se baja de los que ya están dentro: echar a alguien por mover un
  /// número sería una sorpresa desagradable. Tampoco hace falta volver a
  /// dar "listo": esto no cambia cómo se juega, solo quién más puede entrar.
  void _elegirMaxJugadores(Usuario u, int maximo) {
    final (sala, j) = _enLobby(u);
    if (!identical(j, sala.jugadores.first)) {
      throw ErrorProtocolo(
        'solo_anfitrion',
        'Solo quien creó la sala puede cambiar cuántos jugadores caben.',
      );
    }
    if (maximo < sala.jugadores.length) {
      throw ErrorProtocolo(
        'maximo_invalido',
        'Ya hay ${sala.jugadores.length} jugadores en la sala.',
      );
    }
    if (sala.maxJugadores == maximo) return;
    sala.maxJugadores = maximo;
    _difundir(sala);
  }

  /// Solo el anfitrión elige si la partida lleva reloj y de cuánto: cambia
  /// para todos y, como es otra partida, todos vuelven a dar "listo".
  void _elegirTiempo(Usuario u, int segundos) {
    final (sala, j) = _enLobby(u);
    if (!identical(j, sala.jugadores.first)) {
      throw ErrorProtocolo(
        'solo_anfitrion',
        'Solo quien creó la sala puede cambiar el tiempo por ronda.',
      );
    }
    if (sala.segundosTurno == segundos) return;
    sala.segundosTurno = segundos;
    for (final otro in sala.jugadores) {
      otro.listo = false;
    }
    _difundir(sala);
  }

  void _listo(Usuario u, bool listo) {
    final (sala, j) = _enLobby(u);
    if (j.listo == listo) return;
    j.listo = listo;
    _difundir(sala);
    _intentarIniciar(sala);
  }

  void _salir(Usuario u, Conexion c) {
    final sala = _salaDe[u.id];
    final j = sala?.jugador(u.id);
    if (sala == null || j == null) {
      throw ErrorProtocolo('no_en_sala', 'No estás en ninguna sala.');
    }
    sala.partida?.rendir(u.id); // salir en plena partida = conceder
    _quitar(sala, j, motivo: 'salio');
    c.enviar({'tipo': 'saliste'});
  }

  // ---------------------------------------------------------------------------
  // Ayudas
  // ---------------------------------------------------------------------------

  (Sala, JugadorSala) _enLobby(Usuario u) {
    final sala = _salaDe[u.id];
    final j = sala?.jugador(u.id);
    if (sala == null || j == null) {
      throw ErrorProtocolo('no_en_sala', 'No estás en ninguna sala.');
    }
    if (sala.estado != EstadoSala.lobby) {
      throw ErrorProtocolo('partida_en_curso', 'La partida ya empezó.');
    }
    return (sala, j);
  }

  void _quitar(Sala sala, JugadorSala j, {required String motivo}) {
    j.temporizadorSalida?.cancel();
    sala.jugadores.remove(j);
    _salaDe.remove(j.id);
    if (sala.jugadores.isEmpty) {
      sala.partida?.cancelar();
      _salas.remove(sala.codigo);
      return;
    }
    _difundir(sala, evento: {'tipo': motivo, 'nametag': j.nametag});
    // Si el que se fue era el único que faltaba, los demás ya pueden empezar.
    _intentarIniciar(sala);
  }

  void _intentarIniciar(Sala sala) {
    if (sala.estado != EstadoSala.lobby || !sala.todosListos) return;
    sala.estado = EstadoSala.jugando;
    _difundir(sala, tipo: 'partida_iniciada');
    sala.partida = Partida(
      config: _configPartida(sala),
      random: _random,
      jugadores: [
        for (final j in sala.jugadores)
          JugadorPartida(
            id: j.id,
            nametag: j.nametag,
            elo: j.elo,
            nivel: nivelPorNumero(j.nivel)!,
          ),
      ],
      difundir: (msg) => _enviarATodos(sala, msg),
      alTerminar: (_) => _finDePartida(sala),
    )..iniciar();
  }

  /// Tiempos de la partida que va a empezar en [sala]: el reloj es el que
  /// eligió el anfitrión (0 = sin reloj, lo normal). Para poner los números
  /// iniciales se da el doble de tiempo que para una ronda, porque son 6
  /// números; si el entorno fija `INITIAL_VALUES_SECONDS`, manda ese.
  ConfigPartida _configPartida(Sala sala) {
    final segundos = sala.segundosTurno;
    if (segundos <= 0) return ConfigPartida(maxRondas: config.partida.maxRondas);
    return ConfigPartida(
      tiempoTurno: Duration(seconds: segundos),
      tiempoIniciales:
          config.partida.tiempoIniciales ?? Duration(seconds: segundos * 2),
      maxRondas: config.partida.maxRondas,
    );
  }

  /// Al terminar la partida la sala vuelve al lobby (para la revancha).
  /// Los que abandonaron ya no están; los demás tienen que volver a dar "listo".
  ///
  /// El veto dura solo lo que duró esa partida: quien se cayó y no volvió a
  /// tiempo puede entrar otra vez con el código y jugar la siguiente de la
  /// sala. Solo se le cierra la puerta mientras los demás siguen jugando la
  /// que él dejó a medias.
  void _finDePartida(Sala sala) {
    final partida = sala.partida;
    sala.partida = null;
    sala.estado = EstadoSala.lobby;
    sala.vetados.clear();
    for (final j in sala.jugadores) {
      j.listo = false;
    }
    if (sala.jugadores.isNotEmpty) _difundir(sala, evento: {'tipo': 'fin_partida'});
    _apuntarEnElRanking(partida, sala);
  }

  /// Apunta la partida en el ranking, lo último de todo y sin poder hacer
  /// daño.
  ///
  /// Va después de devolver la sala al lobby a propósito: si fallara antes,
  /// la sala se quedaría en "jugando" con una partida ya terminada y nadie
  /// podría ni empezar otra ni entrar. Y va dentro de un try porque escribir
  /// en la base puede fallar por motivos que no son culpa de nadie (disco
  /// lleno, base bloqueada). Perder el ranking de una partida es un
  /// problema pequeño; tumbar el servidor con todas las salas abiertas, no:
  /// una excepción aquí llegaría sin capturar hasta el WebSocket y mataría
  /// el proceso entero.
  void _apuntarEnElRanking(Partida? partida, Sala sala) {
    if (partida == null || !partida.puntuable) return;
    try {
      final cambios = alTerminarPartida?.call(partida);
      if (cambios == null || cambios.isEmpty) return;
      _enviarATodos(sala, {'tipo': 'ranking', 'cambios': cambios});
      // Después del aviso: primero se ve cuánto se ganó o perdió, y luego la
      // sala ya con los números nuevos al lado de cada nombre.
      _refrescarElos(sala, cambios);
    } catch (e, pila) {
      stderr.writeln('No se pudo actualizar el ranking de la partida: $e\n$pila');
    }
  }

  /// Pone en la sala el rating que cada jugador acaba de sacar, y vuelve a
  /// mandar la sala para que todos vean los números nuevos al lado de los
  /// nombres sin tener que salir y entrar.
  ///
  /// Los ratings se toman de [cambios], no de la base de datos: son los
  /// mismos que el ranking acaba de escribir, así que lo que se ve y lo que
  /// se guardó nunca pueden discrepar. A quien ya se fue de la sala no se le
  /// busca: su rating se guardó igual y lo verá al volver a entrar.
  void _refrescarElos(Sala sala, List<Map<String, Object?>> cambios) {
    var hubo = false;
    for (final c in cambios) {
      final elo = c['elo'];
      final j = elo is int ? sala.jugador(c['id'] as String) : null;
      if (j == null || j.elo == elo) continue;
      j.elo = elo as int;
      hubo = true;
    }
    if (hubo) _difundir(sala);
  }

  /// Manda el estado de la sala a todos sus jugadores conectados.
  void _difundir(Sala sala, {String tipo = 'sala', Map<String, Object?>? evento}) =>
      _enviarATodos(sala, {'tipo': tipo, 'sala': sala.toJson(), 'evento': ?evento});

  void _enviarATodos(Sala sala, Map<String, Object?> msg) {
    for (final j in sala.jugadores) {
      _conexionDe[j.id]?.enviar(msg);
    }
  }

  int _nivel(Map<String, Object?> msg) {
    final n = msg['nivel'];
    if (n is! int || nivelPorNumero(n) == null) {
      throw ErrorProtocolo('mapa_invalido', 'Ese mapa no existe.');
    }
    return n;
  }

  /// Cuánta gente cabe, de un mensaje `elegir_max`: entre el mínimo para
  /// jugar y el tope del servidor.
  int _maxJugadores(Map<String, Object?> msg) {
    final n = msg['maximo'];
    if (n is! int || n < config.minJugadores || n > config.maxJugadores) {
      throw ErrorProtocolo(
        'maximo_invalido',
        'La sala admite entre ${config.minJugadores} y '
            '${config.maxJugadores} jugadores.',
      );
    }
    return n;
  }

  /// Segundos por ronda de un mensaje `elegir_tiempo`: 0 (sin reloj) o un
  /// tiempo razonable.
  int _segundosTurno(Map<String, Object?> msg) {
    final s = msg['segundos'];
    if (s is! int ||
        s < 0 ||
        (s > 0 && (s < minSegundosTurno || s > maxSegundosTurno))) {
      throw ErrorProtocolo(
        'tiempo_invalido',
        'El tiempo por ronda tiene que ser 0 (sin reloj) o entre '
            '$minSegundosTurno y $maxSegundosTurno segundos.',
      );
    }
    return s;
  }

  String _codigo(Map<String, Object?> msg) {
    final c = msg['codigo'];
    final codigo = c is String ? c.trim().toUpperCase() : '';
    if (!formatoCodigo.hasMatch(codigo)) {
      throw ErrorProtocolo('sala_no_encontrada', 'No existe una sala con ese código.');
    }
    return codigo;
  }

  String _nuevoCodigo() {
    while (true) {
      final codigo = String.fromCharCodes(List.generate(
        largoCodigo,
        (_) => alfabetoCodigo.codeUnitAt(_random.nextInt(alfabetoCodigo.length)),
      ));
      if (!_salas.containsKey(codigo)) return codigo;
    }
  }
}
