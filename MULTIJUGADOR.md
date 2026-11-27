# Multijugador

Las partidas multijugador usan un WebSocket en `/ws` (en producción, `wss://…/ws`).
Todos los mensajes son objetos JSON con un campo `tipo`.

Estado: **completo** (servidor y app: lobby, partida, desconexiones y resultados).

## Conexión y autenticación

1. Abrir `ws://servidor:3000/ws`.
2. Antes de 10 s, mandar `{"tipo":"auth","token":"<accessToken>"}`.
   El token va en un mensaje, no en la URL (las URLs quedan en logs) ni en una cabecera
   (Flutter Web no deja poner cabeceras a un WebSocket).
3. Respuesta: `{"tipo":"autenticado","user":{id,nametag,elo},"sala":<sala>|null}`.
   `elo` es el rating de la cuenta ya redondeado (**0** si todavía no jugó ninguna partida
   puntuable), para poder mostrarlo desde que se entra. Puede ser negativo: toda cuenta
   empieza en 0 y quien pierde baja de ahí.
   Si `sala` no es null, el jugador ya estaba en una sala (se había caído) y vuelve a ella.

## Mensajes del cliente

| tipo | campos | qué hace |
|---|---|---|
| `crear_sala` | `nivel` (1-4) | Crea una sala con código y entra en ella. |
| `unirse` | `codigo` | Entra a una sala (el código no distingue mayúsculas ni espacios) y juega el mapa de la sala. Si manda `nivel`, se ignora. |
| `elegir_mapa` | `nivel` | Solo el anfitrión: cambia el mapa de la sala para todos y quita el "listo" de todos. |
| `elegir_tiempo` | `segundos` | Solo el anfitrión: reloj por ronda. `0` = sin reloj (lo normal); si no, entre 10 y 600 segundos (la app ofrece 30, 60, 90 y 120). Cambia para todos y quita el "listo" de todos. Error `tiempo_invalido` si el valor no sirve. |
| `listo` | `listo` (bool) | Marca o desmarca "listo". |
| `salir` | — | Sale de la sala. Responde `{"tipo":"saliste"}`. |
| `ping` | — | Responde `{"tipo":"pong"}` (además del ping propio de WebSocket). |
| `iniciales` | `valores`: `[[fila, columna, número], …]` (6) | Pone los números iniciales (fase `iniciales`). |
| `jugada` | `ancla`: `[fila, columna]`, `destino`: `[fila, columna]` | Coloca el otro dado junto al ancla. |
| `pasar` | — | Pasa la ronda sin colocar. |
| `conceder` | — | Se rinde. Sigue viendo la partida. |

## Mensajes del servidor

- `{"tipo":"sala","sala":<sala>,"evento":<evento>?}` cada vez que cambia algo, a todos los de la sala.
- `{"tipo":"partida_iniciada","sala":<sala>}` cuando todos están listos.
- `{"tipo":"partida","partida":<partida>,"evento":<evento>?}` cada vez que cambia la partida.
  También se manda al reconectarse, con todo lo necesario para seguir.
- `{"tipo":"partida_terminada","motivo","resultados":[…],"partida":<partida>}` y después un
  `sala` con `estado: "lobby"` (evento `fin_partida`): se puede jugar la revancha.
- `{"tipo":"error","code","message","en":<tipo del mensaje que lo causó>}`. La conexión sigue abierta.

`<sala>`:
```json
{
  "codigo": "K7M2QX", "estado": "lobby" | "jugando",
  "minJugadores": 2, "maxJugadores": 6, "nivel": 2,
  "segundosTurno": 0,                          // 0 = sin reloj (lo eligió el anfitrión)
  "jugadores": [{
    "id": "...", "nametag": "Ana", "elo": 16,    // rating de ahora, para mostrar junto al nombre
    "nivel": 2, "listo": true, "conectado": true
  }]
}
```

`<evento>` (para mostrar avisos): `{"tipo": "creada"|"unido"|"salio"|"desconectado"|"reconectado"|"abandono", "nametag": "..."}`.
El evento `desconectado` trae además `graciaSegundos`: cuántos segundos tiene para volver.

`<partida>`:
```json
{
  "fase": "iniciales" | "jugando" | "terminada",
  "ronda": 3, "maxRondas": 100, "puntosMeta": 26, "dados": [2, 5],
  "msRestantes": null,                         // null = sin reloj; si no, lo que falta de la ronda
  "jugadores": [{
    "id": "...", "nametag": "Ana", "nivel": 2,
    "elo": 16,                                 // con el que entró a ESTA partida (no cambia al jugar)
    "estado": "jugando" | "concedio" | "abandono",
    "conectado": true, "yaJugo": false, "puntos": 11, "completo": false,
    "celdas": [[0, 2, 1], [1, 5, 2]],          // [fila, columna, número]
    "lugares": {"az1": 1, "ve2": 2}            // lugar en que completó cada zona
  }]
}
```

`resultados`: `[{"id","nametag","nivel","elo","puntos","estado","posicion"}]`, ya ordenados.
`elo` es el rating con el que el jugador **entró** a la partida; el de después llega en el
mensaje `ranking`.

Al terminar una partida puntuable llega `{"tipo":"ranking","cambios":[{id,nametag,elo,cambio}]}`
con el rating nuevo de cada jugador y cuánto se movió, y justo después un `sala` con esos
mismos ratings ya puestos en `jugadores[].elo`: la sala enseña los números nuevos sin que
nadie tenga que salir y volver a entrar.

Eventos de partida: `iniciales`, `ronda` (con `pasaronPorTiempo` si a alguien se le acabó el
tiempo), `jugada` (con `puntosGanados`, `completo` y `zonas`: las zonas que esa jugada dejó
completas, cada una como `{"zona","lugar","puntos"}`), `paso`, `desconectado` (con
`graciaSegundos`), `reconectado`, `concedio`, `abandono`.

Códigos de error: `mapa_invalido`, `sala_no_encontrada`, `sala_llena`, `partida_en_curso`,
`ya_en_sala`, `no_en_sala`, `solo_anfitrion`, `mensaje_invalido`, `mensaje_desconocido`, `sin_partida`,
`no_es_momento`, `iniciales_invalidos`, `jugada_invalida`, `vetado` (abandonó la partida que la
sala sigue jugando; puede volver a entrar cuando esa partida termine).

## Reglas del lobby

- **Todos juegan el mismo mapa**: lo elige quien crea la sala (el anfitrión, el primero de
  `jugadores`) y solo él lo puede cambiar. Si el anfitrión sale, el siguiente pasa a serlo.
- Entre **2 y 6** jugadores. El 7.º recibe `sala_llena`.
- La partida empieza sola cuando hay al menos 2 jugadores, **todos conectados y con "listo"**.
  Si el único que faltaba sale de la sala, los demás empiezan.
- Un usuario solo puede estar en una sala a la vez.
- La sala se borra cuando se va el último jugador.

## Reglas de la partida

- **Cada jugador tiene su propio tablero** (del mismo mapa) y **todos usan los mismos dados**.
  Los tira el servidor (`Random.secure`) y nunca manda una semilla: nadie puede saber los próximos.
- **El reloj lo elige el anfitrión** de cada sala (`elegir_tiempo`): `0` = sin reloj (lo normal) o
  los segundos que dure cada ronda. `TURN_SECONDS` solo fija con qué valor empiezan las salas
  nuevas. Con reloj, para los números iniciales se da el doble de tiempo que para una ronda
  (o `INITIAL_VALUES_SECONDS`, si está configurado).
- **Números iniciales:** sin reloj se espera a que todos pongan sus 6. Con reloj, al acabarse el
  tiempo el servidor pone números válidos al azar a quien no puso los suyos.
- **Rondas simultáneas:** cada uno coloca o pasa. La ronda termina cuando todos los conectados
  jugaron; sin reloj no hay más límite, y con reloj, al acabarse, los que faltan pasan.
- **El servidor valida cada jugada** con `brilliant_reglas` (el mismo código de la app) y calcula
  los puntos. Lo que diga la app sobre puntos se ignora.
- **Puntos por lugar:** el 1.º en completar una zona (mismo id, por ejemplo `az1`) gana los puntos
  de 1.er lugar de su color, el siguiente los de 2.º, etc. Si la completan en la misma ronda,
  comparten lugar.
- **Fin:** cuando alguien completa su tablero (al terminar esa ronda, para que todos hayan tenido
  los mismos turnos), al llegar a 100 rondas (`MAX_ROUNDS`), o si queda un solo jugador en juego.
- **Clasificación:** primero los que siguen en juego, por puntos; después los que concedieron o
  abandonaron. Con los mismos puntos se comparte posición.
- **Conceder** (o salir de la sala): pasas al final de la clasificación. Si solo queda uno, gana.

## Desconexiones

| Situación | Qué pasa |
|---|---|
| Se cae la conexión (Wi-Fi, app cerrada, sin batería) | El servidor lo detecta (cierre o ping de WebSocket sin respuesta cada 15 s). El jugador queda `conectado: false` y **pierde el "listo"**, así nadie empieza con un jugador caído. Los demás reciben el evento `desconectado` (con `graciaSegundos`). |
| Vuelve antes de 30 s (`RECONNECT_GRACE_SECONDS`, en el lobby) | Al autenticarse recibe su sala en `autenticado.sala` y los demás reciben `reconectado`. |
| No vuelve a tiempo | Sale de la sala (evento `abandono`). |
| Se cae **en plena partida** | La ronda **lo espera**: a nadie se le pasan los turnos solos. Tiene 10 s (`RECONNECT_GRACE_GAME_SECONDS`) para volver. Si no queda nadie conectado, las rondas avanzan solo por tiempo. |
| Vuelve a la partida (antes de 10 s) | Recibe `autenticado` y un `partida` con su tablero, los dados de la ronda y si ya jugó; sigue jugando. |
| No vuelve a la partida a tiempo | Cuenta como **abandono**: pierde, queda al final de la clasificación y sale de la sala. Mientras esa partida siga, no puede volver a unirse (error `vetado`), para no dejar a medias a los que quedaron jugando; **al terminar la partida el veto se levanta** y puede entrar otra vez con el código para jugar la siguiente. Si solo queda un jugador, gana. |
| Se reinicia el servidor | Las salas y partidas viven en memoria y se pierden (las cuentas no). |
| Abre la cuenta en otra conexión | La vieja recibe el error `sesion_reemplazada` y se cierra con código 4002; la nueva conserva la sala. |
| Intenta entrar con su cuenta en **otro dispositivo** | No se puede mientras esta conexión esté abierta (login 409 `sesion_activa`). Si cierra sesión o borra la cuenta, esta conexión recibe el error `sesion_cerrada` y el cierre 4004. |
| Token vencido al reconectar | Cierre 4001: la app debe renovar el token (`/auth/refresh`) y volver a conectar. |

## Códigos de cierre

| Código | Motivo | Qué debe hacer la app |
|---|---|---|
| 4000 | El servidor se apaga | Reintentar más tarde. |
| 4001 | No autenticado (token inválido/vencido o no llegó a tiempo) | Renovar token y reconectar. |
| 4002 | Sesión reemplazada por otra conexión | No reconectar automáticamente. |
| 4003 | Mensaje inválido: >4 KB, binario o >20 mensajes/s | Es un error de la app. |
| 4004 | La sesión se cerró (se entró con la cuenta en otro dispositivo, se cerró sesión o se borró la cuenta) | Volver al inicio de sesión. No reconectar. |
| otro / sin código | Se cortó la red | Reconectar con espera creciente (1 s, 2 s, 4 s… máx. 15 s). |

## Seguridad

- Cada mensaje: máximo 4 KB, solo texto JSON, máximo 20 por segundo por conexión.
- Códigos de sala de 6 caracteres aleatorios (`Random.secure`) de un alfabeto de 31 símbolos
  (887 millones de combinaciones), sin caracteres que se confundan (0/O, 1/I/L).
- `/ws` pasa por los mismos filtros que la API: HTTPS obligatorio en producción y límite por IP.
- Las jugadas se validan en el servidor con el paquete `brilliant_reglas`, que está copiado en `packages/brilliant_reglas`
  (es el mismo código que usa la app: si cambian las reglas, hay que copiarlas en los dos lados).
