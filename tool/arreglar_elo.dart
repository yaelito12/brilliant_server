// Pasa a la base nueva los ratings que se quedaron en la vieja.
//
// El ELO inicial era 1200 y pasó a ser 0 (ver `eloInicialVisible`). El cambio
// no tocó la base de datos, así que a quien ya tenía fila de rating le quedó
// un número de la base vieja: en el ranking salían 1184 puntos tras una sola
// partida perdida, que con K=32 es imposible.
//
// Cómo se sabe quién está en la base vieja, sin adivinar: una partida mueve
// como mucho `factorK` puntos, así que tras N partidas nadie puede estar a
// más de 32*N de donde empezó. A quien se pase por mucho y encaje al restarle
// 1200, se le resta. Al final la suma de todos tiene que dar 0, porque el
// ELO es de suma cero; si no da, no se escribe nada.
//
//   dart run tool/arreglar_elo.dart            (solo mira y avisa)
//   dart run tool/arreglar_elo.dart --aplicar  (lo corrige)
import 'dart:io';

import 'package:brilliant_server/src/elo.dart';
import 'package:sqlite3/sqlite3.dart';

/// Lo que valía una cuenta nueva antes, en centésimas.
const _baseVieja = 1200 * 100;

void main(List<String> args) {
  final aplicar = args.contains('--aplicar');
  final ruta = args.firstWhere(
    (a) => !a.startsWith('--'),
    orElse: () => 'data/brilliant.db',
  );
  if (!File(ruta).existsSync()) {
    stderr.writeln('No encuentro la base de datos en $ruta');
    exit(1);
  }

  final db = sqlite3.open(ruta);
  final filas = db.select('''
    SELECT u.id, u.nametag, r.elo, r.partidas
    FROM ratings r JOIN users u ON u.id = r.user_id
    ORDER BY r.elo DESC
  ''');

  final porArreglar = <({String id, String nametag, int antes, int despues})>[];
  var suma = 0;

  print('Ratings guardados (en puntos):');
  for (final f in filas) {
    final elo = f['elo'] as int;
    final partidas = f['partidas'] as int;
    suma += elo;

    // Lo más lejos de 0 a lo que se puede llegar en `partidas` partidas.
    final tope = factorK * 100 * partidas;
    final sinLaBase = elo - _baseVieja;
    final estaEnLaBaseVieja = elo.abs() > tope && sinLaBase.abs() <= tope;

    print(
      '  ${(f['nametag'] as String).padRight(12)} '
      '${eloVisible(elo).toString().padLeft(6)}  '
      '($partidas partidas, como mucho ±${eloVisible(tope)})'
      '${estaEnLaBaseVieja ? '  <- base vieja, queda en ${eloVisible(sinLaBase)}' : ''}',
    );

    if (estaEnLaBaseVieja) {
      porArreglar.add((
        id: f['id'] as String,
        nametag: f['nametag'] as String,
        antes: elo,
        despues: sinLaBase,
      ));
    }
  }

  final sumaFinal = suma - porArreglar.length * _baseVieja;
  print('');
  print('Suma ahora:    ${eloVisible(suma)}');
  print('Suma al final: ${eloVisible(sumaFinal)}  (tiene que ser 0)');

  if (porArreglar.isEmpty) {
    print('\nNo hay nada que arreglar.');
    db.close();
    return;
  }
  if (sumaFinal != 0) {
    stderr.writeln(
      '\nNo cuadra: la suma quedaría en ${eloVisible(sumaFinal)} y no en 0. '
      'No se toca nada.',
    );
    db.close();
    exit(1);
  }
  if (!aplicar) {
    print('\nEsto es solo una revisión. Para corregirlo: --aplicar');
    db.close();
    return;
  }

  final copia = '$ruta.antes-de-arreglar-elo';
  File(ruta).copySync(copia);
  print('\nCopia de seguridad: $copia');

  db.execute('BEGIN');
  try {
    for (final p in porArreglar) {
      db.execute('UPDATE ratings SET elo = ? WHERE user_id = ?', [
        p.despues,
        p.id,
      ]);
    }
    final total =
        db.select('SELECT COALESCE(SUM(elo), 0) AS s FROM ratings').first['s']
            as int;
    if (total != 0) throw StateError('la suma quedó en $total, no en 0');
    db.execute('COMMIT');
  } catch (e) {
    db.execute('ROLLBACK');
    stderr.writeln('No se pudo: $e (no se cambió nada)');
    db.close();
    exit(1);
  }

  for (final p in porArreglar) {
    print('  ${p.nametag}: ${eloVisible(p.antes)} -> ${eloVisible(p.despues)}');
  }
  print('Listo.');
  db.close();
}
