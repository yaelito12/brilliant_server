// Pruebas del cálculo de ELO: es aritmética pura, así que se puede probar
// sin servidor, sin base de datos y sin partidas.
//
// Los ratings van en centésimas (ver `elo.dart`); aquí se escriben con
// [punto] para que se lean como lo que ve el jugador.
import 'package:brilliant_server/brilliant_server.dart';
import 'package:test/test.dart';

/// Pasa puntos a las centésimas en que trabaja el cálculo.
int punto(num p) => (p * 100).round();

/// Jugador con rating [elo] (en puntos) que quedó en la posición [posicion].
ResultadoElo j(String id, int posicion, [num elo = 1200]) =>
    (id: id, posicion: posicion, elo: punto(elo));

int suma(Map<String, int> cambios) => cambios.values.fold(0, (a, b) => a + b);

void main() {
  group('dos jugadores', () {
    test('mismo rating: el ganador sube la mitad de K y el otro lo pierde', () {
      final c = cambiosElo([j('ana', 1), j('beto', 2)]);
      expect(c['ana'], punto(16), reason: 'K/2 con rating igual');
      expect(c['beto'], punto(-16));
      expect(suma(c), 0);
    });

    test('empate entre iguales: nadie se mueve', () {
      final c = cambiosElo([j('ana', 1), j('beto', 1)]);
      expect(c, {'ana': 0, 'beto': 0});
    });

    test('ganar al favorito da más puntos que ganar al débil', () {
      final sorpresa = cambiosElo([j('ana', 1, 1000), j('beto', 2, 1400)]);
      final esperada = cambiosElo([j('ana', 1, 1400), j('beto', 2, 1000)]);
      expect(sorpresa['ana']!, greaterThan(esperada['ana']!));
      expect(sorpresa['ana']!, lessThanOrEqualTo(punto(factorK)));
      expect(suma(sorpresa), 0);
      expect(suma(esperada), 0);
    });

    test('empatar con alguien mucho mejor sube el rating', () {
      final c = cambiosElo([j('ana', 1, 1000), j('beto', 1, 1400)]);
      expect(c['ana']!, greaterThan(0));
      expect(c['beto']!, lessThan(0));
      expect(suma(c), 0);
    });
  });

  group('varios jugadores', () {
    test('seis jugadores: suma cero y nadie se pasa de K', () {
      final c = cambiosElo([
        j('a', 1, 1500),
        j('b', 2, 1200),
        j('c', 3, 1310),
        j('d', 4, 900),
        j('e', 5, 1050),
        j('f', 6, 1400),
      ]);
      expect(suma(c), 0, reason: 'lo que gana uno lo pierden los demás');
      for (final MapEntry(:key, :value) in c.entries) {
        expect(value.abs(), lessThanOrEqualTo(punto(factorK)), reason: key);
      }
      expect(c['a']!, greaterThan(0), reason: 'quedó primero');
      expect(c['f']!, lessThan(0), reason: 'último y era el 2º mejor');
    });

    test('ganar una de 6 mueve parecido a ganar una de 2', () {
      final dos = cambiosElo([j('a', 1), j('b', 2)]);
      final seis = cambiosElo([for (var i = 1; i <= 6; i++) j('j$i', i)]);
      // Con la media, el primero de 6 gana lo mismo que el de 2 (no 5 veces).
      expect(eloVisible(seis['j1']!), eloVisible(dos['a']!));
    });

    test('empate triple en lo alto: los tres cobran lo mismo', () {
      final c = cambiosElo([j('a', 1), j('b', 1), j('c', 1), j('d', 4)]);
      expect(eloVisible(c['a']!), eloVisible(c['b']!));
      expect(eloVisible(c['b']!), eloVisible(c['c']!));
      expect(c['d']!, lessThan(0));
      expect(suma(c), 0);
    });

    test('todos empatados: nadie se mueve', () {
      final c = cambiosElo([for (var i = 0; i < 5; i++) j('j$i', 1)]);
      expect(c.values.every((v) => v == 0), isTrue);
    });

    test('la suma es cero con ratings que obligan a redondear', () {
      // Varias combinaciones raras: el redondeo nunca puede crear ni perder
      // puntos del sistema.
      for (var semilla = 0; semilla < 40; semilla++) {
        final jugadores = [
          for (var i = 0; i < 2 + semilla % 5; i++)
            j(
              'j$i',
              1 + (i * semilla) % 3,
              900 + (i * 137 + semilla * 29) % 700 + semilla / 7,
            ),
        ];
        expect(
          suma(cambiosElo(jugadores)),
          0,
          reason: 'semilla $semilla con ${jugadores.length} jugadores',
        );
      }
    });
  });

  group('empezar en cero', () {
    test('una cuenta nueva vale 0', () {
      expect(eloInicialVisible, 0);
      expect(eloInicial, 0);
      expect(eloVisible(eloInicial), 0);
    });

    test('el punto de partida no cambia ningún resultado', () {
      // Lo que mueve el rating son las DIFERENCIAS, no el valor absoluto:
      // la misma partida jugada desde 0 o desde 1200 da los mismos cambios.
      // Por eso se pudo pasar de 1200 a 0 sin tocar el cálculo.
      for (final base in [0, 1200, -500, 3000]) {
        final c = cambiosElo([
          j('ana', 1, base),
          j('beto', 2, base),
          j('carla', 3, base + 200),
        ]);
        expect(c, cambiosElo([
          j('ana', 1, 0),
          j('beto', 2, 0),
          j('carla', 3, 200),
        ]), reason: 'partiendo de $base');
      }
    });

    test('desde 0 se puede bajar a negativo y sigue cuadrando', () {
      var ana = eloInicial;
      var beto = eloInicial;
      for (var i = 0; i < 10; i++) {
        final c = cambiosElo([
          (id: 'ana', posicion: 2, elo: ana),
          (id: 'beto', posicion: 1, elo: beto),
        ]);
        ana += c['ana']!;
        beto += c['beto']!;
        expect(ana + beto, 0, reason: 'partida $i: la suma sigue siendo 0');
      }
      expect(eloVisible(ana), lessThan(0), reason: 'perdió 10 seguidas');
      expect(eloVisible(beto), greaterThan(0));
      expect(eloVisible(ana), -eloVisible(beto));
    });
  });

  group('casos raros', () {
    test('un solo jugador no mueve nada', () {
      expect(cambiosElo([j('ana', 1)]), {'ana': 0});
    });

    test('sin jugadores no revienta', () {
      expect(cambiosElo([]), isEmpty);
    });

    test('ratings extremos no se salen de K', () {
      final c = cambiosElo([j('ana', 1, 100), j('beto', 2, 3000)]);
      expect(c['ana'], punto(factorK), reason: 'máxima sorpresa posible');
      expect(c['beto'], punto(-factorK));
    });

    test('eloVisible redondea las centésimas', () {
      expect(eloVisible(eloInicial), 0, reason: 'toda cuenta empieza en 0');
      expect(eloVisible(punto(15.4)), 15);
      expect(eloVisible(punto(15.6)), 16);
      // Negativo: normal, empezando en 0 quien pierde baja de ahí.
      expect(eloVisible(punto(-16)), -16);
      expect(eloVisible(punto(-15.6)), -16);
    });
  });
}
