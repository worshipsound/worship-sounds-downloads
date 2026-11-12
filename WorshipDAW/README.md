# Worship DAW

Un DAW pensado para equipos de alabanza: tan directo como REAPER, con una interfaz oscura y moderna,
y **una sola base de código para Mac y iPhone/iPad** (SwiftUI + AVAudioEngine).

## Qué hace hoy (v0.1)

| Área | Funciones |
|---|---|
| **Proyectos** | Plantillas worship (Banda completa, Acústico, Voces, Multitracks en vivo), BPM, tonalidad, compás. Autoguardado. Deshacer/Rehacer. |
| **Tempo** | Al cambiar el BPM todo sigue en el mismo compás: MIDI, secciones, marcadores y audio (se estira sin cambiar la afinación, siempre desde el original). Con el candado 🔒 junto al BPM cambia solo el tempo y la grilla. Los plugins que siguen el tempo (baterías con grooves, arpegiadores, delays) reciben tempo, compás y posición: arrancan desde el cursor, en sincronía. |
| **Arreglo** | Línea de tiempo con regla de compases, grilla con *snap*, zoom (pinch / ⌘+ / ⌘−), seguir cursor. |
| **Estructura** | Secciones de canción (Intro, Verso, Pre‑Coro, Coro, Puente, Interludio, Tag, Vamp, Final) con colores; clic para saltar, "Repetir esta sección" para ensayar. |
| **Clips** | Importar (wav, aiff, mp3, m4a, caf…) desde archivo o arrastrando; mover (también entre pistas), recortar bordes, dividir (S), duplicar, eliminar. Formas de onda en caché. Varios archivos a la vez = una pista por stem. |
| **Grabación** | Grabación multipista: cada pista armada graba su propia entrada de la interfaz (Entrada 1, Entradas 3/4…). |
| **Mezcla** | Fader con medidor, paneo, EQ de 3 bandas por canal, Mute/Solo/Rec, auriculares 🎧 para escucharte con los plugins de la pista mientras tocas o cantas. Pistas de envío (reverb, delay) con las pistas adheridas y niveles de envío antes o después del fader. Plugins en el master. |
| **Plugins** | Inserta Audio Units (AUv2 en Mac, AUv3 en Mac y iPhone) con su interfaz nativa. Los plugins **Worship Sounds** aparecen primero. El estado de cada plugin se guarda en el proyecto. |
| **Click** | Metrónomo con acento. |
| **Audio y MIDI** | Preferencias como REAPER: interfaz de entrada y salida, frecuencia, buffer y latencia; controladores MIDI con *Aprender MIDI*. |
| **Marcadores** | M inserta, 1–9 salta; selección de tiempo arrastrando en la regla. |
| **En vivo** (iPhone) | Pads grandes por sección para navegar la canción en el ensayo o el domingo. |
| **MIDI** | Pistas de instrumento con cualquier AU, tocar en vivo con tu controlador, grabar MIDI viendo las notas mientras tocas y editarlo en el piano roll, que abre en su propia ventana (cuantizar, transponer, velocidad, legato). Importar y exportar archivos `.mid`. |
| **Plugins** | Audio Units y **VST3** (Mac). Cada plugin abre en su propia ventana, del tamaño real de su interfaz. Los VST3 se escanean en un proceso aparte; Preferencias › Plugins muestra el estado. |
| **Exportar** | Mezcla a WAV 24‑bit / 48 kHz (render offline) y compartir. MIDI a `.mid` (ítem o pista, con tempo y compás). |

### Ideas para el arreglo (asistente)

Botón ✨ de la barra de arriba (o **Pista › Ideas para el arreglo…**, ⇧⌘I). Analiza lo trabajado —las notas MIDI y
también el audio grabado (acordes por compás y golpes)— y propone partes: bajo, batería, pad, keys/arpegio, cuerdas y
contracanto. Cada una respeta la tonalidad, el tempo, los acordes de cada sección y la rítmica, y crece con la energía
de cada sección (verso suave, coro intenso, redoble antes de las partes fuertes). Se suma como pista MIDI (un ítem por
sección) con el plugin de Worship Sounds que corresponde si está instalado; "Otra variante" la reescribe, y se edita
en el piano roll como cualquier MIDI. El motor (`WorshipDAWCore/Arranger.swift`) corre en la app, sin internet.

### Crear canción con IA (desde cero)

En la pantalla de inicio, **Crear canción con IA** (o **Pista › Crear canción con IA…**): eliges tonalidad, estilo
(balada, tiempo medio, movida), tempo y si suma cuerdas. Escribe un proyecto nuevo con Intro, Verso 1, Pre-Coro, Coro,
Verso 2, Pre-Coro, Coro, Puente, Coro final (más intenso) y Final, y las pistas Melodía, Bajo, Batería, Piano, Pad
(y Cuerdas): melodía en frases que preguntan y responden (el coro vuelve igual y el coro final sube), bajo con grooves
por sección, subidas y fills, batería que se arma en el pre-coro y explota en el coro final. Todo en MIDI editable
(`WorshipDAWCore/SongWriter.swift`). Usa WorshipBass, WorshipDrumms y WorshipKeys; si WorshipKeys no encuentra su
biblioteca de sonidos, la melodía, el piano, el pad y las cuerdas usan los sonidos General MIDI de Apple.

### Idioma

La app está en español (menús incluidos). En **Preferencias › General › Idioma** se elige English (o el idioma del
sistema); se aplica al volver a abrir la app. Los textos están en `App/Localizable.xcstrings` (la clave es el texto
en español); los que se arman en código pasan por `tr(_:)`.

### Atajos (los de REAPER por defecto)

| Tecla | Acción |
|---|---|
| Espacio | Reproducir / detener (vuelve al cursor de edición) |
| ⌘R | Grabar |
| R | Repetir (loop) |
| Clic en un ítem | Seleccionarlo y llevar el cursor ahí (⇧ o ⌘ + clic suma a la selección) |
| S | Dividir en el cursor (los ítems seleccionados, o todos los que cruza) |
| ⌘C / ⌘X / ⌘V | Copiar / cortar / pegar ítems en el cursor |
| ⌘A | Seleccionar todos los ítems |
| Arrastrar en vacío | Rectángulo de selección |
| Rueda del mouse / ⌥ + rueda | Zoom donde está el mouse / alto de las pistas |
| ⌥ + arrastrar el borde de un clip | Estirar o comprimir el audio |
| ⌘D / ⌫ | Duplicar / eliminar ítem |
| ⌘T | Insertar pista |
| M / 1–9 | Insertar marcador / ir al marcador |
| [ / ] | Marcador o sección anterior / siguiente |
| Inicio / Fin | Principio / final del proyecto |
| Esc | Quitar selección de tiempo |
| + / − | Zoom |
| ⌘M | Mezclador |
| ⌥⌘R | Renderizar mezcla |
| ⌘, | Preferencias (audio y MIDI) |
| ⌘I | Importar audio o MIDI (también arrastrando archivos) |
| ⌥⌘E | Exportar MIDI (ítem o pista seleccionada) |
| ⌘Z / ⇧⌘Z | Deshacer / Rehacer |

Arrastra en la regla para crear una selección de tiempo (el loop la sigue). Haz clic derecho en el
botón **R** de una pista para elegir su entrada de grabación. Clic derecho en un canal del mezclador ›
**Aprender MIDI** para asignar un control de tu controlador.

La comparación completa con REAPER, con lo que ya está y lo que falta, está en [docs/REAPER.md](docs/REAPER.md).

## Cómo compilar

Requisitos: Xcode 16 o superior, macOS 15+ para el destino Mac, iOS 18+ para iPhone/iPad.

```bash
brew install xcodegen
cd WorshipDAW
xcodegen generate
open WorshipDAW.xcodeproj
```

Elige el esquema **WorshipDAW-macOS** o **WorshipDAW-iOS**, selecciona tu equipo de firma
(Signing & Capabilities) y ejecuta. Los tests del núcleo corren con:

```bash
swift test --package-path Packages/WorshipDAWCore
```

El workflow `.github/workflows/worship-daw.yml` compila ambas plataformas y corre los tests en cada push.

## Arquitectura

```
WorshipDAW/
├── project.yml                  # XcodeGen: targets iOS y macOS que comparten App/
├── Packages/WorshipDAWCore/     # Modelo puro en Swift (sin audio), con tests
│   ├── Models.swift             # Project, Track, Clip, SongSection, PluginRef…
│   ├── Timeline.swift           # segundos ⇄ compás/tiempo, snap, timecode
│   ├── Editing.swift            # dividir, recortar, mover, secciones, solo/mute
│   ├── Templates.swift          # plantillas worship
│   ├── ProjectStore.swift       # carpeta .worship (project.json + Audio/ + Peaks/)
│   └── StandardMIDIFile.swift   # importar / exportar archivos .mid
├── App/
│   ├── Audio/                   # AVAudioEngine: reproducción, grabación, click, AU, exportación
│   ├── State/                   # AppModel (biblioteca) y Session (proyecto abierto, deshacer)
│   ├── UI/                      # SwiftUI: transporte, arreglo, mezclador, editor MIDI, ventanas de plugins
│   ├── VST3/                    # (Mac) puente VST3 → Audio Unit, escáner y catálogo
│   └── Testing/SelfTest.swift   # (Debug, Mac) prueba automática de la app real
├── ThirdParty/vst3sdk/          # VST3 SDK de Steinberg 3.8.1 (MIT), solo lo necesario para alojar plugins
└── Support/                     # entitlements de macOS
```

### Prueba automática (Mac)

La compilación Debug incluye una prueba que maneja la app real (crea un proyecto, graba MIDI simulado, usa el
editor MIDI con teclado y mouse, carga AU y VST3, exporta…) y escribe `report.json` con capturas:

```bash
open -n "build/Build/Products/Debug/Worship DAW.app" --args -WorshipSelfTest /tmp/worship-selftest
```

**Cadena de audio por pista:** `AVAudioPlayerNode → EQ 3 bandas → Inserts AU/VST3 → Fader (vol/pan) → Master`.
Todo el audio importado o grabado se convierte a 48 kHz estéreo float para que cualquier clip se
reproduzca sin conversión en tiempo real y con sincronía de muestra entre pistas.

**Formato de proyecto:** una carpeta `Nombre.worship/` con `project.json` legible, `Audio/` y `Peaks/`.
En Mac vive en `~/Documents/Worship DAW/`; en iPhone en *Archivos › En mi iPhone › Worship DAW › Proyectos*.

## Próximos pasos sugeridos

- Ruteo de click y guía a salidas separadas (in‑ears) con interfaces multicanal.
- Compensación de latencia de grabación y count‑in.
- Fades y ganancia por clip; crossfades automáticos.
- Automatización de paneo y de parámetros de plugins (la de volumen ya está: botón **A** en la cabecera).
- Mapa de tempo y cambios de compás.
- Transposición / time‑stretch de stems (AVAudioUnitTimePitch).
- Sincronización de proyectos entre Mac y iPhone (iCloud Drive).
- Instrumentos AU/MIDI.
