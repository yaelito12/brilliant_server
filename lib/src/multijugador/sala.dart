import 'dart:async';

import '../app.dart' show Usuario;
import '../elo.dart' show eloInicialVisible;
import 'partida.dart';

enum EstadoSala { lobby, jugando }

/// Un jugador dentro de una sala.
class JugadorSala {
  final String id;
  final String nametag;

  /// Rating ELO del jugador, ya redondeado a lo que se le enseña. Viaja con
  /// la sala para poder mostrarlo al lado de cada nombre. Se refresca al
  /// terminar cada partida puntuable, así que la sala siempre enseña el
  /// rating de ahora y no el de cuando se entró.
  int elo;

  /// Número del mapa (nivel oficial). Es el mismo para toda la sala.
  int nivel;
  bool listo = false;
  bool conectado = true;

  /// Mientras está desconectado: cuenta atrás para sacarlo de la sala.
  Timer? temporizadorSalida;

  JugadorSala(Usuario u, this.nivel, {this.elo = eloInicialVisible})
    : id = u.id,
      nametag = u.nametag;

  Map<String, Object?> toJson() => {
    'id': id,
    'nametag': nametag,
    'elo': elo,
    'nivel': nivel,
    'listo': listo,
    'conectado': conectado,
  };
}

/// Una sala de juego. Se crea con un código de invitación y empieza cuando
/// hay entre [minJugadores] y [maxJugadores] y todos dieron "listo".
class Sala {
  final String codigo;
  final int minJugadores;

  /// Cuánta gente cabe, elegido por el anfitrión. Nunca por debajo de
  /// [minJugadores] ni de los que ya están dentro, ni por encima de
  /// [topeJugadores].
  int maxJugadores;

  /// Lo máximo que permite este servidor. El anfitrión elige por debajo.
  final int topeJugadores;
  EstadoSala estado = EstadoSala.lobby;

  /// Segundos que dura cada ronda, elegidos por el anfitrión. 0 = sin reloj
  /// (lo normal): la ronda dura hasta que todos jueguen o pasen. Para poner
  /// los números iniciales se da el doble de tiempo.
  int segundosTurno;

  /// En orden de llegada.
  final List<JugadorSala> jugadores = [];

  /// Usuarios que abandonaron la partida en curso (se desconectaron y no
  /// volvieron a tiempo): no pueden volver a entrar mientras esa partida
  /// siga, para no dejar a medias a los que quedaron jugando. Al terminar
  /// la partida se vacía: en la siguiente de la sala vuelven a ser
  /// bienvenidos.
  final Set<String> vetados = {};

  /// La partida en curso (solo con [estado] == jugando).
  Partida? partida;

  Sala({
    required this.codigo,
    required this.minJugadores,
    required this.maxJugadores,
    int? topeJugadores,
    this.segundosTurno = 0,
  }) : topeJugadores = topeJugadores ?? maxJugadores;

  JugadorSala? jugador(String userId) {
    for (final j in jugadores) {
      if (j.id == userId) return j;
    }
    return null;
  }

  bool get llena => jugadores.length >= maxJugadores;

  /// Mapa de la sala: todos juegan el mismo (el que eligió el anfitrión,
  /// que es el primero de [jugadores]).
  int get nivel => jugadores.first.nivel;

  /// true si ya se puede empezar: suficientes jugadores, todos conectados y listos.
  bool get todosListos =>
      jugadores.length >= minJugadores &&
      jugadores.every((j) => j.listo && j.conectado);

  Map<String, Object?> toJson() => {
    'codigo': codigo,
    'estado': estado.name,
    'minJugadores': minJugadores,
    'maxJugadores': maxJugadores,
    // El tope del servidor, para que la app sepa hasta dónde puede ofrecer
    // sin inventárselo ni acabar pidiendo algo que se va a rechazar.
    'topeJugadores': topeJugadores,
    'segundosTurno': segundosTurno,
    if (jugadores.isNotEmpty) 'nivel': nivel,
    'jugadores': [for (final j in jugadores) j.toJson()],
  };
}
