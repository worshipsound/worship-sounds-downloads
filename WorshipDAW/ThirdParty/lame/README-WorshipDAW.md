# LAME (codificador MP3) para "Exportar mezcla MP3"

macOS no trae codificador MP3, así que la app lleva LAME 4.0 y mpg123 1.33.7 (LGPL, ver `COPYING-*.txt`)
como bibliotecas dinámicas aparte en `Contents/Frameworks`. La app las abre con `dlopen` solo al exportar MP3
(`App/Audio/MP3Encoder.swift`): se pueden reemplazar por otra versión compilada sin tocar la app, como pide la LGPL.

Origen: las compilaciones de Homebrew (arm64, macOS 26 o más nuevo). Se cambiaron los nombres de instalación para
que se busquen junto a la app:

    install_name_tool -id @rpath/libmp3lame.0.dylib \
        -change /opt/homebrew/opt/mpg123/lib/libmpg123.0.dylib @loader_path/libmpg123.0.dylib libmp3lame.0.dylib
    install_name_tool -id @rpath/libmpg123.0.dylib libmpg123.0.dylib

Al compilar, Xcode las copia a Frameworks y las firma con la misma identidad que la app.
En un Mac más viejo que macOS 26 la exportación MP3 avisa que no está disponible; el resto de la app anda igual.
