// Propiedades que el cálculo de ELO tiene que cumplir SIEMPRE, no solo en
// los casos de ejemplo de `elo_test.dart`.
//
// Son las que hacen que el ranking se pueda creer: que nadie gane por
// quedar peor, que el total no se infle, que el redondeo no desvíe a nadie
// y que, a la larga, quien juega mejor termine arriba.
import 'dart:math';

import 'package:brilliant_server/brilliant_server.dart';
import 'package:test/test.dart';

int punto(num p) => (p * 100).round();

ResultadoElo j(String id, int posicion, [num elo = 1200]) =>
    (id: id, posicion: posicion, elo: punto(elo));

int suma(Map<String, int> cambios) => cambios.values.fold(0, (a, b) => a + b);

/// Clasificaciones al azar pero reproducibles: entre 2 y 6 jugadores, con
/// ratings de todo tipo y con empates a propósito (compartir posición es
/// normal en este juego: se empata en puntos).
List<ResultadoElo> alAzar(Random r) {
  final n = 2 + r.nextInt(5);
  return [
    for (var i = 0; i < n; i++)
      (
        id: 'j$i',
        // Posiciones de 1 a n con repetidos: así salen empates.
        posicion: 1 + r.nextInt(n),
        elo: punto(600 + r.nextInt(1600) + r.nextDouble()),
      ),
  ];
}

void main() {
  group('propiedades con clasificaciones al azar', () {
    test('la suma de los cambios es siempre exactamente cero', () {
      final r = Random(1);
      for (var i = 0; i < 3000; i++) {
        final jugadores = alAzar(r);
        expect(suma(cambiosElo(jugadores)), 0, reason: '$jugadores');
      }
    });

    test('nadie gana ni pierde más de K en una sola partida', () {
      final r = Random(2);
      for (var i = 0; i < 3000; i++) {
        final jugadores = alAzar(r);
        final c = cambiosElo(jugadores);
        for (final MapEntry(:key, :value) in c.entries) {
          expect(
            value.abs(),
            lessThanOrEqualTo(punto(factorK)),
            reason: '$key en $jugadores',
          );
        }
      }
    });

    test('quedar mejor nunca paga menos que quedar peor', () {
      // Con el mismo rating de partida, el cambio tiene que ir en el mismo
      // orden que la clasificación. Si no, convendría perder.
      final r = Random(3);
      for (var i = 0; i < 2000; i++) {
        final n = 2 + r.nextInt(5);
        final elo = punto(900 + r.nextInt(600));
        final jugadores = [
          for (var k = 0; k < n; k++) (id: 'j$k', posicion: k + 1, elo: elo),
        ];
        final c = cambiosElo(jugadores);
        for (var k = 0; k + 1 < n; k++) {
          expect(
            c['j$k']!,
            greaterThan(c['j${k + 1}']!),
            reason: 'el $k.º tiene que cobrar más que el ${k + 1}.º',
          );
        }
      }
    });

    test('empatar con alguien da lo mismo a los dos si tenían el mismo rating', () {
      final r = Random(4);
      for (var i = 0; i < 1000; i++) {
        final elo = punto(800 + r.nextInt(800));
        final c = cambiosElo([
          (id: 'a', posicion: 1, elo: elo),
          (id: 'b', posicion: 1, elo: elo),
          (id: 'c', posicion: 3, elo: punto(1000 + r.nextInt(500))),
        ]);
        // No se les exige el mismo número exacto: cuando el reparto de la
        // suma cero deja un sobrante, a uno le toca una centésima más (está
        // explicado en `elo.dart`, y es el precio de que la suma dé cero).
        // Lo que sí se exige es que la diferencia no pase de ahí: 0,01
        // puntos no mueven el rating de nadie de forma apreciable.
        expect(
          (c['a']! - c['b']!).abs(),
          lessThanOrEqualTo(1),
          reason: 'mismo rating y misma posición: 0,01 de diferencia como mucho',
        );
      }
    });

    test('el redondeo no desvía a nadie más de una centésima', () {
      // El reparto del sobrante (ver `_redondearSumaCero`) nunca puede
      // alejar a un jugador más de 0,01 puntos de su cambio exacto: si no,
      // se notaría en lo que se le muestra.
      final r = Random(5);
      for (var i = 0; i < 2000; i++) {
        final jugadores = alAzar(r);
        final c = cambiosElo(jugadores);
        final n = jugadores.length;
        for (final yo in jugadores) {
          // El exacto, calculado aquí aparte con la misma fórmula.
          var acumulado = 0.0;
          for (final rival in jugadores) {
            if (rival.id == yo.id) continue;
            final esperado =
                1 / (1 + pow(10, (rival.elo - yo.elo) / 40000));
            final real = yo.posicion < rival.posicion
                ? 1.0
                : yo.posicion == rival.posicion
                ? 0.5
                : 0.0;
            acumulado += real - esperado;
          }
          final exacto = factorK * 100 * acumulado / (n - 1);
          expect(
            (c[yo.id]! - exacto).abs(),
            lessThanOrEqualTo(1.0),
            reason: '${yo.id} en $jugadores',
          );
        }
      }
    });

    test('a quien le ponen peor posición le pagan menos', () {
      // Los mismos jugadores con los mismos ratings, pero la clasificación
      // al revés: a quien pasó a ganarle a menos rivales le tiene que
      // quedar un cambio menor. Es la propiedad que impide que a alguien le
      // convenga dejarse perder.
      final r = Random(6);
      for (var i = 0; i < 1000; i++) {
        final n = 2 + r.nextInt(5);
        final elos = [for (var k = 0; k < n; k++) punto(900 + r.nextInt(700))];
        final normal = cambiosElo([
          for (var k = 0; k < n; k++)
            (id: 'j$k', posicion: k + 1, elo: elos[k]),
        ]);
        final invertido = cambiosElo([
          for (var k = 0; k < n; k++)
            (id: 'j$k', posicion: n - k, elo: elos[k]),
        ]);
        for (var k = 0; k < n; k++) {
          // Rivales a los que le gana en cada caso.
          final ganaNormal = n - k - 1;
          final ganaInvertido = k;
          if (ganaNormal == ganaInvertido) continue;
          final id = 'j$k';
          if (ganaNormal > ganaInvertido) {
            expect(normal[id]!, greaterThan(invertido[id]!), reason: id);
          } else {
            expect(normal[id]!, lessThan(invertido[id]!), reason: id);
          }
        }
      }
    });
  });

  group('a la larga', () {
    test('quien gana siempre acaba arriba, y el total no se mueve', () {
      // Tres jugadores, 300 partidas: gana siempre el mismo, el segundo
      // queda segundo y el tercero último.
      var elos = {'bueno': eloInicial, 'medio': eloInicial, 'malo': eloInicial};
      final total = elos.values.reduce((a, b) => a + b);
      for (var partida = 0; partida < 300; partida++) {
        final c = cambiosElo([
          (id: 'bueno', posicion: 1, elo: elos['bueno']!),
          (id: 'medio', posicion: 2, elo: elos['medio']!),
          (id: 'malo', posicion: 3, elo: elos['malo']!),
        ]);
        elos = {
          for (final MapEntry(:key, :value) in elos.entries)
            key: value + c[key]!,
        };
        expect(
          elos.values.reduce((a, b) => a + b),
          total,
          reason: 'partida $partida: el sistema no inventa ni pierde puntos',
        );
      }
      expect(eloVisible(elos['bueno']!), greaterThan(eloInicial ~/ 100));
      expect(eloVisible(elos['malo']!), lessThan(eloInicial ~/ 100));
      expect(elos['bueno']!, greaterThan(elos['medio']!));
      expect(elos['medio']!, greaterThan(elos['malo']!));
    });

    test('ganar sin parar no dispara el rating al infinito', () {
      // Es la gracia del ELO: cuanto más alto estás, menos te paga ganarle
      // a los mismos. Al final los cambios se hacen diminutos.
      var mio = eloInicial;
      for (var i = 0; i < 400; i++) {
        final c = cambiosElo([
          (id: 'yo', posicion: 1, elo: mio),
          (id: 'otro', posicion: 2, elo: eloInicial),
        ]);
        mio += c['yo']!;
      }
      final ultimo = cambiosElo([
        (id: 'yo', posicion: 1, elo: mio),
        (id: 'otro', posicion: 2, elo: eloInicial),
      ])['yo']!;
      expect(
        ultimo,
        lessThan(punto(1)),
        reason: 'ganar al mismo rival ya casi no paga',
      );
    });

    test('empatar siempre entre iguales deja el rating quieto', () {
      var a = eloInicial;
      var b = eloInicial;
      for (var i = 0; i < 100; i++) {
        final c = cambiosElo([
          (id: 'a', posicion: 1, elo: a),
          (id: 'b', posicion: 1, elo: b),
        ]);
        a += c['a']!;
        b += c['b']!;
      }
      expect(a, eloInicial);
      expect(b, eloInicial);
    });
  });
}
