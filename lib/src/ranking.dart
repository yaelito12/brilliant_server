import 'package:sqlite3/sqlite3.dart';

import 'elo.dart';

/// Cómo terminó un jugador la partida (lo que el ranking necesita saber).
typedef PuestoFinal = ({String id, String nametag, int posicion});

/// Una fila de la tabla de clasificación, con el [elo] ya redondeado a lo
/// que se le enseña al jugador.
typedef FilaRanking = ({
  String id,
  String nametag,
  int elo,
  int partidas,
  int ganadas,
});

/// Cómo le fue a un jugador en el ranking tras la última partida. [elo] y
/// [cambio] van redondeados, y el cambio es la diferencia entre los dos
/// ratings ya redondeados: así lo que se muestra siempre cuadra.
typedef CambioRanking = ({String id, String nametag, int elo, int cambio});

int _ahora() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Ranking ELO de las cuentas. Es la única parte del ranking que habla con la
/// base de datos; el cálculo vive aparte, en `elo.dart`.
class Ranking {
  final Database db;

  Ranking(this.db);

  /// Rating interno de [userId] en centésimas ([eloInicial] si todavía no
  /// jugó ninguna partida).
  int centesimasDe(String userId) {
    final f = db.select('SELECT elo FROM ratings WHERE user_id = ?', [userId]);
    return f.isEmpty ? eloInicial : f.first['elo'] as int;
  }

  /// Rating de [userId] tal y como se le enseña.
  int de(String userId) => eloVisible(centesimasDe(userId));

  /// Clasificación general, de mejor a peor. Solo cuentas que ya jugaron.
  List<FilaRanking> tabla({int limite = 50}) => [
    for (final f in db.select(
      '''SELECT r.user_id, u.nametag, r.elo, r.partidas, r.ganadas
         FROM ratings r JOIN users u ON u.id = r.user_id
         ORDER BY r.elo DESC, r.ganadas DESC, u.nametag ASC
         LIMIT ?''',
      [limite],
    ))
      (
        id: f['user_id'] as String,
        nametag: f['nametag'] as String,
        elo: eloVisible(f['elo'] as int),
        partidas: f['partidas'] as int,
        ganadas: f['ganadas'] as int,
      ),
  ];

  /// Apunta una partida terminada: actualiza el rating de cada jugador y
  /// devuelve cómo quedaron.
  ///
  /// Se salta a quien borró su cuenta mientras jugaba (su rating ya no
  /// existe), y si con eso quedan menos de dos no apunta nada: un resultado
  /// con un solo jugador no dice nada del nivel de nadie.
  ///
  /// Todo va en una transacción: o se guardan los ratings de todos o no se
  /// guarda ninguno, para que el ranking nunca quede a medias.
  List<CambioRanking> aplicar(List<PuestoFinal> clasificacion) {
    final jugadores = [
      for (final p in clasificacion)
        if (_existe(p.id)) p,
    ];
    if (jugadores.length < 2) return const [];

    final antes = {for (final p in jugadores) p.id: centesimasDe(p.id)};
    final cambios = cambiosElo([
      for (final p in jugadores)
        (id: p.id, posicion: p.posicion, elo: antes[p.id]!),
    ]);

    db.execute('BEGIN IMMEDIATE');
    try {
      for (final p in jugadores) {
        db.execute(
          '''INSERT INTO ratings (user_id, elo, partidas, ganadas, updated_at)
             VALUES (?, ?, 1, ?, ?)
             ON CONFLICT(user_id) DO UPDATE SET
               elo        = ratings.elo + ?,
               partidas   = ratings.partidas + 1,
               ganadas    = ratings.ganadas + ?,
               updated_at = excluded.updated_at''',
          [
            p.id,
            antes[p.id]! + cambios[p.id]!,
            p.posicion == 1 ? 1 : 0,
            _ahora(),
            cambios[p.id]!,
            p.posicion == 1 ? 1 : 0,
          ],
        );
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }

    return [
      for (final p in jugadores)
        (
          id: p.id,
          nametag: p.nametag,
          elo: eloVisible(antes[p.id]! + cambios[p.id]!),
          cambio:
              eloVisible(antes[p.id]! + cambios[p.id]!) -
              eloVisible(antes[p.id]!),
        ),
    ];
  }

  bool _existe(String userId) =>
      db.select('SELECT 1 FROM users WHERE id = ?', [userId]).isNotEmpty;
}

/// Apunta en [ranking] la clasificación final de una partida (la misma lista
/// que se les manda a los jugadores al terminar) y devuelve cómo quedó el
/// ELO de cada uno, listo para enviar.
///
/// Es la costura entre el multijugador y el ranking: el lobby no sabe de
/// base de datos y el ranking no sabe de partidas.
List<Map<String, Object?>> apuntarClasificacion(
  Ranking ranking,
  List<Map<String, Object?>>? resultados,
) => [
  for (final c in ranking.aplicar([
    for (final r in resultados ?? const <Map<String, Object?>>[])
      (
        id: r['id'] as String,
        nametag: r['nametag'] as String,
        posicion: r['posicion'] as int,
      ),
  ]))
    {'id': c.id, 'nametag': c.nametag, 'elo': c.elo, 'cambio': c.cambio},
];
