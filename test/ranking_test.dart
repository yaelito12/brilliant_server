// Pruebas del ranking contra una base de datos de verdad (en memoria):
// qué se guarda, qué no se guarda y qué pasa en los casos raros.
import 'package:brilliant_server/brilliant_server.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

late Database db;
late Ranking ranking;

/// Crea una cuenta y devuelve su id.
String cuenta(String nametag) {
  final id = 'id-$nametag';
  db.execute(
    'INSERT INTO users (id, nametag, nametag_lower, password_hash, created_at)'
    ' VALUES (?, ?, ?, ?, 0)',
    [id, nametag, nametag.toLowerCase(), 'x'],
  );
  return id;
}

PuestoFinal puesto(String nametag, int posicion) =>
    (id: 'id-$nametag', nametag: nametag, posicion: posicion);

void main() {
  setUp(() {
    db = abrirDb(':memory:');
    ranking = Ranking(db);
  });

  tearDown(() => db.close());

  test('una cuenta nueva vale 0 y no ocupa fila', () {
    final id = cuenta('Ana');
    expect(ranking.de(id), eloInicialVisible);
    expect(ranking.de(id), 0);
    expect(ranking.tabla(), isEmpty);
  });

  test('una partida normal mueve los ratings y cuenta la victoria', () {
    cuenta('Ana');
    cuenta('Beto');

    final cambios = ranking.aplicar([puesto('Ana', 1), puesto('Beto', 2)]);

    // Empezando los dos en 0: el ganador queda en +16 y el otro en -16.
    expect(cambios.map((c) => [c.nametag, c.elo, c.cambio]), [
      ['Ana', 16, 16],
      ['Beto', -16, -16],
    ]);
    final tabla = ranking.tabla();
    expect(tabla.map((f) => [f.nametag, f.elo, f.partidas, f.ganadas]), [
      ['Ana', 16, 1, 1],
      ['Beto', -16, 1, 0],
    ]);
  });

  test('la suma de los ratings no cambia partida tras partida', () {
    for (final n in ['Ana', 'Beto', 'Carla', 'Dani']) {
      cuenta(n);
    }
    // Todos empiezan en 0, así que el total es 0 y tiene que seguir siéndolo.
    const total = 4 * eloInicialVisible;
    for (var i = 0; i < 25; i++) {
      // Posiciones que van rotando, para mover bien los ratings.
      ranking.aplicar([
        puesto('Ana', 1 + i % 4),
        puesto('Beto', 1 + (i + 1) % 4),
        puesto('Carla', 1 + (i + 2) % 4),
        puesto('Dani', 1 + (i + 3) % 4),
      ]);
      final suma = ranking
          .tabla()
          .fold(0, (a, f) => a + ranking.centesimasDe(f.id));
      expect(suma, total * 100, reason: 'tras ${i + 1} partidas');
    }
  });

  test('el empate reparte medio punto y no mueve a iguales', () {
    cuenta('Ana');
    cuenta('Beto');
    final cambios = ranking.aplicar([puesto('Ana', 1), puesto('Beto', 1)]);
    expect(cambios.every((c) => c.cambio == 0), isTrue);
    // Aun sin moverse, la partida se les apunta.
    expect(ranking.tabla().map((f) => f.partidas), [1, 1]);
  });

  test('quien borró su cuenta a mitad de partida se salta', () {
    cuenta('Ana');
    cuenta('Beto');
    cuenta('Carla');
    db.execute('DELETE FROM users WHERE id = ?', ['id-Beto']);

    final cambios = ranking.aplicar([
      puesto('Ana', 1),
      puesto('Beto', 2),
      puesto('Carla', 3),
    ]);

    expect(cambios.map((c) => c.nametag), ['Ana', 'Carla']);
    expect(ranking.tabla(), hasLength(2));
  });

  test('si solo queda un jugador vivo no se apunta nada', () {
    cuenta('Ana');
    cuenta('Beto');
    db.execute('DELETE FROM users WHERE id = ?', ['id-Beto']);

    expect(ranking.aplicar([puesto('Ana', 1), puesto('Beto', 2)]), isEmpty);
    expect(ranking.tabla(), isEmpty);
  });

  test('borrar la cuenta borra su rating (no quedan filas sueltas)', () {
    cuenta('Ana');
    cuenta('Beto');
    ranking.aplicar([puesto('Ana', 1), puesto('Beto', 2)]);
    expect(ranking.tabla(), hasLength(2));

    db.execute('DELETE FROM users WHERE id = ?', ['id-Beto']);

    expect(ranking.tabla().map((f) => f.nametag), ['Ana']);
    expect(
      db.select('SELECT 1 FROM ratings WHERE user_id = ?', ['id-Beto']),
      isEmpty,
      reason: 'el ON DELETE CASCADE tiene que limpiarlo',
    );
  });

  test('la tabla ordena por rating de mayor a menor', () {
    for (final n in ['Ana', 'Beto', 'Carla']) {
      cuenta(n);
    }
    ranking.aplicar([
      puesto('Carla', 1),
      puesto('Ana', 2),
      puesto('Beto', 3),
    ]);
    expect(ranking.tabla().map((f) => f.nametag), ['Carla', 'Ana', 'Beto']);
  });
}
