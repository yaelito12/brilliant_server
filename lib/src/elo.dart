import 'dart:math';

/// Los ratings se guardan en centésimas de punto.
///
/// Si se guardaran en puntos enteros habría que redondear el cambio de cada
/// partida, y entonces no salen las cuentas: o el sistema inventa puntos de
/// la nada, o dos jugadores que empataron cobran distinto porque a uno le
/// toca el punto del redondeo. Con centésimas el error queda en 0,01 y no se
/// nota ni al mostrarlo ni al sumarlo.
const _escala = 100;

/// Rating con el que empieza toda cuenta nueva, tal y como se le enseña al
/// jugador: **0**.
///
/// El ajedrez arranca en 1200 para no tener que enseñar números negativos,
/// pero al cálculo le da igual el punto de partida: solo cuentan las
/// diferencias entre jugadores, así que empezar todos en 0 da exactamente
/// los mismos emparejamientos y los mismos cambios que empezar todos en
/// 1200. Lo que cambia es lo que se lee: con 0, el rating dice directamente
/// cuánto has ganado o perdido desde que empezaste, y quien no ha jugado
/// nada tiene 0 en vez de un número que parece sacado de la nada.
///
/// Como contrapartida, el rating **puede ser negativo** (quien pierde desde
/// el principio baja de 0). Está previsto: se guarda, se muestra y se ordena
/// igual que cualquier otro valor.
const eloInicialVisible = 0;

/// El mismo rating inicial, en centésimas (lo que se guarda).
const eloInicial = eloInicialVisible * _escala;

/// El rating tal y como se le enseña al jugador.
int eloVisible(int rating) => (rating / _escala).round();

/// Cuánto puede mover una sola partida el rating de un jugador, en puntos.
///
/// Es el mismo para todos los de la partida, a propósito: así la suma de los
/// cambios es exactamente cero y el ranking no se infla ni se desinfla con el
/// tiempo. (El ajedrez real usa una K distinta por jugador según su nivel y
/// sus partidas jugadas, pero entonces deja de ser suma cero.)
const factorK = 32;

/// Un jugador tal y como terminó la partida: su posición en la clasificación
/// final (1 = primero, se repite si hubo empate) y el rating que traía.
typedef ResultadoElo = ({String id, int posicion, int elo});

/// Cuánto cambia el rating de cada jugador después de una partida, en
/// centésimas.
///
/// Es el ELO del ajedrez extendido a varios jugadores: cada uno se compara
/// con cada rival como si entre los dos hubieran jugado una partida suelta
/// (gana quien quedó en mejor posición; medio punto para cada uno si
/// comparten posición) y su cambio es la media de esas comparaciones.
///
/// Con la media, una partida de 6 mueve el rating más o menos como una de 2,
/// y nadie puede ganar ni perder más de [factorK] puntos en una sola partida
/// —ni aunque los otros cinco abandonen a la vez—.
///
/// La suma de todos los cambios es exactamente 0: lo que gana uno lo pierden
/// los demás. Es aritmética pura: no toca la base de datos, no hace esperas y
/// no puede lanzar excepciones, así que nunca puede tumbar una partida.
Map<String, int> cambiosElo(List<ResultadoElo> jugadores, {int k = factorK}) {
  final n = jugadores.length;
  if (n < 2) return {for (final j in jugadores) j.id: 0};

  final exactos = <String, double>{};
  for (var i = 0; i < n; i++) {
    final yo = jugadores[i];
    var suma = 0.0;
    for (var j = 0; j < n; j++) {
      if (i == j) continue;
      final rival = jugadores[j];
      // Probabilidad de que yo le gane, según la diferencia de rating.
      final esperado = 1 / (1 + pow(10, (rival.elo - yo.elo) / (400 * _escala)));
      final real = yo.posicion < rival.posicion
          ? 1.0
          : yo.posicion == rival.posicion
          ? 0.5
          : 0.0;
      suma += real - esperado;
    }
    exactos[yo.id] = k * _escala * suma / (n - 1);
  }
  return _redondearSumaCero(exactos);
}

/// Pasa los cambios a centésimas enteras sin romper la suma cero.
///
/// Redondear cada uno por su cuenta deja un sobrante de una o dos
/// centésimas; se reparte entre quienes más perdieron al redondear, así
/// nadie se aleja más de 0,01 puntos de su valor exacto y el total vuelve a
/// dar 0.
Map<String, int> _redondearSumaCero(Map<String, double> exactos) {
  final redondeados = {
    for (final MapEntry(:key, :value) in exactos.entries) key: value.round(),
  };
  var sobra = -redondeados.values.fold(0, (a, b) => a + b);
  if (sobra == 0) return redondeados;

  final paso = sobra > 0 ? 1 : -1;
  final orden = exactos.keys.toList()
    ..sort((a, b) {
      final restoA = (exactos[a]! - redondeados[a]!) * paso;
      final restoB = (exactos[b]! - redondeados[b]!) * paso;
      return restoB.compareTo(restoA);
    });
  for (var i = 0; sobra != 0; i = (i + 1) % orden.length) {
    redondeados[orden[i]] = redondeados[orden[i]]! + paso;
    sobra -= paso;
  }
  return redondeados;
}
