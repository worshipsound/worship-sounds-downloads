# Worship DAW frente a REAPER

Objetivo: que alguien que viene de REAPER se sienta en casa. Mismo modelo mental (pistas, ítems,
cursor de edición, selección de tiempo, marcadores), mismos atajos por defecto y mismas
preferencias de audio y MIDI. La diferencia es el diseño visual y las funciones pensadas para worship.

Estado: ✅ hecho · 🟡 parcial · ⏳ pendiente

## 1. Cómo funciona REAPER (y qué copiamos)

### Transporte y cursores
| REAPER | Worship DAW | Estado |
|---|---|---|
| Cursor de edición y cursor de reproducción separados. Clic en la regla o en una pista mueve el cursor de edición. | `editCursor` y `playhead` separados. | ✅ |
| La reproducción arranca en el cursor de edición; al detener vuelve ahí. | Igual. | ✅ |
| Espacio = reproducir/detener. ⌘R (Ctrl+R) = grabar. R = repetir. | Igual. | ✅ |
| Inicio / Fin = principio / final del proyecto. | Igual. | ✅ |
| Arrastrar en la regla = selección de tiempo; el loop la sigue. Esc la quita. | Igual. | ✅ |
| Pausa (Enter), scrub, avance rápido. | — | ⏳ |

### Pistas (Track Control Panel)
| REAPER | Worship DAW | Estado |
|---|---|---|
| Volumen, paneo, Mute, Solo, armar (R). | Igual en la cabecera y en el mezclador. | ✅ |
| Clic derecho en el botón de armar: elegir entrada (mono, estéreo, ninguna). | Igual. | ✅ |
| Grabación multipista: cada pista armada graba su entrada al mismo tiempo. | Igual (se graba la interfaz completa y cada pista toma sus canales). | ✅ |
| Monitoreo de entrada (escucharte con efectos mientras grabas): apagado / encendido / automático estilo cinta. | Botón de auriculares 🎧 en cada pista y en el mezclador: un clic arma la pista y te escuchas a través de su EQ, sus plugins (amplificador de guitarra, rack de voz…) y sus envíos, también mientras suena la canción. Clic derecho para el modo. | ✅ |
| Compensación de latencia de grabación (latencia del driver + ajuste manual). | Igual, en Preferencias › Audio › Grabación. | ✅ |
| Cuenta previa antes de grabar. | 0, 1 o 2 compases; la cuenta no queda en la toma. | ✅ |
| Botón FX: cadena de plugins por pista. | Inserts por pista en el mezclador. | ✅ |
| Sends/receives y buses. | Pista de envío (bus) con sus efectos; "Recibe de" para adherir pistas; cada envío con nivel, antes/después del fader y silencio. El solo conserva la reverb de la pista en solo; no se pueden armar circuitos. | ✅ |
| Cambio de tempo con timebase "beats" (posición, largo y estirado del audio) o solo la grilla. | Candado junto al BPM: abierto = todo se ajusta (el audio se estira sin cambiar la afinación, con el estirador de Apple); cerrado = solo tempo y grilla. | ✅ |
| Tempo, compás y posición para los plugins (sincronía de grooves, arpegiadores, delays). | AU (host callbacks y bloques de AUv3) y VST3 (ProcessContext), desde el cursor. | ✅ |
| FX en el master. | Plugins del master (mezcla → plugins → fader master → salida), con "+" en el canal Master. | ✅ |
| Carpetas (folder tracks). | — | ⏳ |
| Envolvente de volumen. | Botón **A** en la cabecera: línea de volumen sobre la pista; clic agrega un punto, arrastrar lo mueve, ⌥ + clic o clic derecho lo borra. Se puede desactivar sin borrar. Suena en vivo y en la exportación; sigue los cambios de tempo. Se multiplica con el fader (el fader queda como ajuste general). | ✅ |
| Envolventes de paneo y de parámetros de plugins; escribir automatización moviendo el fader. | — | ⏳ |
| Arrastrar pistas para cambiar el orden. | Arrastrar la cabecera arriba o abajo; también "Subir / Bajar pista" con clic derecho. | ✅ |
| ⌘T = insertar pista. | Igual. | ✅ |

### Ítems (clips) y edición
| REAPER | Worship DAW | Estado |
|---|---|---|
| Mover ítems (también entre pistas), recortar bordes. | Igual. | ✅ |
| Imán (snap) prendido o apagado; la grilla se afina con el zoom. | Botón del imán junto a "+ Pista" (y menú Ítem): prendido = todo va a la grilla visible (compás, negra, corchea o semicorchea según el zoom); apagado = te mueves y cortas en cualquier punto. Se recuerda. | ✅ |
| Grilla elegible (Grid: 1/4, 1/8, 1/16, tresillos…) y líneas por encima de los ítems. | Botón junto al imán: Automática (según el zoom), Compás, 1/2 … 1/64 y Tresillos; se guarda en el proyecto. "Líneas sobre los clips" dibuja compás y tiempos encima del audio para ver el tempo. | ✅ |
| Rueda del mouse = zoom horizontal donde está el mouse; con modificador, alto de pistas. | Rueda = zoom donde está el mouse; ⌥ + rueda = alto de todas las pistas; ⌘ + rueda = subir/bajar; ⇧ + rueda = izquierda/derecha. En el trackpad: deslizar mueve, ⌘ + deslizar o pellizcar hace zoom. | ✅ |
| Arrastrar en una zona vacía = rectángulo de selección de ítems. | Igual (⇧ o ⌘ suma a la selección); después se aplica cualquier orden a todos: borrar, mover, copiar, invertir, mono, efectos… | ✅ |
| Alto de cada pista (arrastrar el borde de abajo del panel de la pista). | Igual; doble clic en el borde vuelve al alto normal. | ✅ |
| Alt + arrastrar el borde de un ítem = estirar el audio (cambia la velocidad). | ⌥ + arrastrar el borde: estira o comprime sin cambiar el tono. | ✅ |
| Aplicar los FX de la pista a los ítems. | Clic derecho › "Aplicar los efectos prendidos de la pista" (o a toda la pista desde su cabecera): el audio queda procesado con los plugins prendidos; si se procesó toda la pista, esos plugins quedan apagados para no sonar dos veces. | ✅ |
| Clic en un ítem lo selecciona y lleva el cursor ahí; Ctrl + clic suma a la selección. | Igual (⇧ o ⌘ + clic suma o quita). Arrastrar un ítem seleccionado mueve todos los seleccionados. | ✅ |
| S = dividir en el cursor (ítems seleccionados o todos los que cruza), queda seleccionada la parte derecha. | Igual, también ítems MIDI (las notas que cruzan el corte se parten). "Dividir en la selección de tiempo" deja seleccionado el tramo del medio. | ✅ |
| Ctrl+C / Ctrl+X / Ctrl+V: copiar, cortar y pegar ítems en el cursor de edición. | ⌘C / ⌘X / ⌘V (y ⌘A seleccionar todo): pega en la pista seleccionada, conservando la distancia entre ítems y pistas; el cursor pasa al final de lo pegado. | ✅ |
| Propiedades del ítem: modo de canales (mono, solo izquierdo/derecho, invertir estéreo). | Clic derecho › Estéreo / mono: mono (L+R), solo izquierdo, solo derecho, invertir L/R y "mono → estéreo" (ensanchar). | ✅ |
| Invertir ítems (reversa). | Clic derecho › Invertir; actúa sobre todos los seleccionados. Se procesa desde el archivo original (sin pérdida acumulada). | ✅ |
| ⌘D duplicar, ⌫ eliminar, ⌘Z / ⇧⌘Z deshacer / rehacer. | Igual. | ✅ |
| Fades y volumen por ítem con las esquinas y el borde superior. | — | ⏳ |
| Tomas (takes) y comping. | Cada grabación crea un ítem nuevo. | 🟡 |
| Ripple editing, crossfades automáticos. | — | ⏳ |

### Marcadores y regiones
| REAPER | Worship DAW | Estado |
|---|---|---|
| M = insertar marcador; 1–9 = ir al marcador N. | Igual. | ✅ |
| Regiones con nombre. | "Secciones" (Intro, Verso, Coro…) con colores; clic para saltar, repetir sección. | ✅ |
| Gestor de regiones y marcadores, render por región. | — | ⏳ |

### Mezclador
| REAPER | Worship DAW | Estado |
|---|---|---|
| ⌘M abre el mezclador. | Igual. | ✅ |
| Fader, paneo, medidor, M/S/R, master. | Igual, más EQ de 3 bandas por canal. | ✅ |

### Render
| REAPER | Worship DAW | Estado |
|---|---|---|
| ⌥⌘R (Ctrl+Alt+R) renderizar el master a WAV. | WAV 24-bit / 48 kHz, render offline. | ✅ |
| Render de stems, regiones, MP3, normalización. | — | ⏳ |

## 2. Preferencias › Audio (interfaz de audio)

REAPER en Mac usa Core Audio: eliges dispositivo de entrada y salida, pides frecuencia de muestreo
y tamaño de buffer, y ves la latencia resultante. Lo mismo aquí:

- **Mac:** lista de todas las interfaces Core Audio con su número de entradas y salidas.
  Entrada y salida separadas, frecuencia de muestreo, buffer (32–2048) y latencia calculada.
  Igual que REAPER, por defecto **no** cambia la frecuencia ni el buffer del dispositivo
  ("La del dispositivo"), salvo que lo pidas.
- **iPhone/iPad:** interfaces USB-C / Lightning, micrófono interno o auriculares (AVAudioSession).
  Pide todas las entradas disponibles para grabar multicanal desde la interfaz.

## 3. Preferencias › MIDI (controladores)

- Detecta todos los controladores con CoreMIDI (USB, Bluetooth, red) al conectarlos, y puedes
  desactivar los que no uses (como "Enable input" en REAPER).
- **Aprender MIDI (Learn):** clic derecho en un canal del mezclador › Aprender MIDI › Volumen,
  Paneo, Mute, Solo o Armar, y mueve el control. El transporte (reproducir, grabar, repetir,
  marcadores, inicio) se aprende en Preferencias › MIDI. Las asignaciones se guardan en la app.
- ⏳ Superficies de control Mackie Control / HUI (faders motorizados) y OSC.
- ✅ Pistas de instrumento (MIDI) con cualquier instrumento AU (pianos, pads, sintes, samplers). Por defecto, el
  piano General MIDI de Apple en Mac y el sampler de Apple en iPhone. Insertar con ⇧⌘T o el menú "+ Pista".
- ✅ Tocar en vivo: el teclado suena en las pistas de instrumento armadas (o en la seleccionada si no hay ninguna armada),
  directo desde el hilo de CoreMIDI para mínima latencia. Notas, sustain, pitch bend y CC pasan al instrumento.
- ✅ Grabar MIDI (⌘R) en las pistas de instrumento armadas, compensando la latencia de salida, y reproducirlo
  sincronizado con el audio; también se incluye al renderizar. Mientras grabas, la toma se dibuja en vivo
  (región roja con las notas que vas tocando), como en REAPER.
- ✅ Editor MIDI (piano roll) en su propia ventana: doble clic en un ítem MIDI. Se puede mover, agrandar,
  minimizar o cerrar y seguir editando el audio. Teclado con escucha previa, lápiz para dibujar,
  selección por rectángulo, mover / alargar notas con la grilla, doble clic en una nota la borra, carril de velocidad.
- ✅ Cuantizar (Q) a 1, 1/2, 1/4, 1/8, 1/16, 1/32 y tresillos, con intensidad (25–100 %) y opción de duración.
  Transponer (↑/↓, ⇧ = octava, o los botones −8va / −1 / +1 / +8va), mover con ←/→, legato, duplicar (⌘D),
  seleccionar todo (⌘A). Sin notas seleccionadas, cuantizar, transponer y mover se aplican a todo el ítem.
- ✅ Exportar MIDI (.mid, con tempo y compás): botón en el editor, clic derecho en el ítem o en la pista, ⌥⌘E.
- ✅ Importar MIDI: ⌘I o arrastrar un .mid a una pista de instrumento (o a una zona vacía para crear una pista).
  Se acomoda al tempo del proyecto.
- ✅ Alargar o acortar un ítem MIDI arrastrando su borde derecho.
- ✅ En el editor MIDI, clic o arrastre en la regla (o clic en un espacio vacío) coloca el cursor de edición;
  Play / Espacio arranca desde ahí y al detener vuelve al cursor. Ajusta a la grilla; con ⇧, libre.
- ✅ Doble clic en una zona vacía de una pista de instrumento crea un ítem MIDI de 4 compases para dibujar.
- ⏳ Controladores continuos (CC, pitch bend) en el editor, escalas y acordes, humanizar.

## 4. Plugins: que tus plugins abran igual que en REAPER

REAPER carga VST, VST3, AU y CLAP. Worship DAW carga **Audio Units** (el formato de Apple) y, en Mac, **VST3**:

| Plataforma | Formato | Tus plugins Worship Sounds |
|---|---|---|
| Mac | AU v2, AUv3 y VST3 | ✅ Ya funcionan: los instaladores incluyen AU y VST3. Aparecen primero en la lista y abren con su propia interfaz. |
| iPhone/iPad | Solo AUv3 (extensión de app) | Hay que compilar la versión AUv3 para iOS. JUCE la genera activando el formato "AUv3" en el proyecto. |

- El estado de cada plugin (presets, perillas) se guarda dentro del proyecto, como en REAPER.
- ✅ VST3 en Mac (SDK de Steinberg 3.8.1, licencia MIT, en `ThirdParty/vst3sdk`). Cada VST3 se presenta al motor de
  audio como un Audio Unit, así que funciona igual: efectos e instrumentos, MIDI en vivo y grabado, tempo y compás
  para los plugins sincronizados, controles MIDI (CC, pitch bend) según el propio plugin, estado guardado en el
  proyecto, exportación y su ventana. En la lista de plugins cada uno muestra si es AU o VST3.
- ✅ Los VST3 se escanean en un proceso aparte (si uno se cierra al cargar, el DAW sigue) y queda una caché; solo
  se vuelven a revisar los que cambian. Preferencias › Plugins muestra cuántos hay, los que no cargaron y
  "Volver a buscar".
- ✅ Plugins protegidos con iLok/PACE (soothe2, spiff, VocAlign…): la app tiene los permisos que necesitan para
  descifrar su código al cargarse (sin ellos macOS cerraba el DAW, también con sus versiones AU).
- ⏳ CLAP y VST2.

## 5. Próximas fases sugeridas

1. ~~Monitoreo de entrada con efectos y compensación de latencia al grabar.~~ ✅
2. Fades, volumen por ítem y crossfades.
3. ~~Envolvente de volumen.~~ ✅ Falta: paneo, parámetros de plugins y escritura moviendo el fader o por MIDI.
4. Carpetas, sends y buses (click y guía a salidas separadas para in-ears).
5. Mackie Control / HUI para controladores con faders motorizados.
6. ~~Pistas MIDI con instrumentos AU y piano roll.~~ ✅
7. Editor de acciones y atajos personalizables (como la lista de acciones de REAPER, F4).
