// Lee (sin tocar nada) los ratings guardados, para ver de qué base vienen.
import 'package:sqlite3/sqlite3.dart';

import 'package:brilliant_server/src/elo.dart';

void main(List<String> args) {
  final ruta = args.isEmpty ? 'data/brilliant.db' : args.first;
  final db = sqlite3.open(ruta, mode: OpenMode.readOnly);

  final filas = db.select('''
    SELECT u.nametag, u.created_at, r.elo, r.partidas, r.ganadas
    FROM users u LEFT JOIN ratings r ON r.user_id = u.id
    ORDER BY r.elo DESC NULLS LAST, u.created_at
  ''');

  print('nametag        creado       elo(cent)  visible  partidas  ganadas');
  var suma = 0;
  for (final f in filas) {
    final cent = (f['elo'] as int?) ?? eloInicial;
    suma += cent;
    final creado = DateTime.fromMillisecondsSinceEpoch(
      (f['created_at'] as int) * 1000,
    ).toIso8601String().substring(0, 10);
    print(
      '${(f['nametag'] as String).padRight(14)} $creado '
      '${cent.toString().padLeft(9)} '
      '${eloVisible(cent).toString().padLeft(8)} '
      '${((f['partidas'] as int?) ?? 0).toString().padLeft(9)} '
      '${((f['ganadas'] as int?) ?? 0).toString().padLeft(8)}',
    );
  }
  print('');
  print('jugadores: ${filas.length}');
  print('suma de ratings: $suma centésimas = ${eloVisible(suma)} visibles');
  print('');
  print('El ELO es de suma cero y toda cuenta empieza en 0, así que entre');
  print('las cuentas que han jugado entre ellas esto da 0. Si no da 0 no');
  print('tiene por qué haber un error: al borrar una cuenta se borra su');
  print('rating con ella, y los puntos que tenía se van con la cuenta.');
  db.close();
}
