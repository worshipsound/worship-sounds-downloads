// Puente a plugins VST3 (solo Mac). Cada plugin VST3 se registra como un Audio Unit dentro del proceso,
// así el motor de audio (AVAudioEngine) lo usa igual que a cualquier AU: cadena de efectos, MIDI,
// bypass, estado guardado en el proyecto y ventana del editor.

#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WSVST3Host : NSObject

/// Contadores internos de un VST3 cargado (para diagnóstico y pruebas). Vacío si no es un VST3.
+ (NSDictionary<NSString *, id> *)diagnosticsForAudioUnit:(AUAudioUnit *)unit;

/// Carpetas estándar con plugins VST3 (/Library y ~/Library › Audio › Plug-Ins › VST3), con subcarpetas.
+ (NSArray<NSString *> *)modulePaths;

/// Lee las clases de un módulo .vst3. Carga el plugin: llamarlo solo desde el proceso de escaneo aparte.
/// Cada diccionario tiene: uid, name, vendor, version, subCategories, instrument (NSNumber BOOL).
+ (nullable NSArray<NSDictionary<NSString *, id> *> *)scanModuleAtPath:(NSString *)path
                                                                 error:(NSString *_Nullable *_Nullable)error;

/// Registra una clase VST3 como Audio Unit en este proceso con la descripción indicada.
+ (BOOL)registerPluginAtPath:(NSString *)path
                         uid:(NSString *)uid
                        name:(NSString *)name
                      vendor:(NSString *)vendor
        componentDescription:(AudioComponentDescription)description;

/// Datos del transporte para los plugins (tempo, compás, reproducción, posición en segundos).
+ (void)setTransportTempo:(double)bpm
                numerator:(int)numerator
              denominator:(int)denominator
                  playing:(BOOL)playing
          positionSeconds:(double)position;

@end

NS_ASSUME_NONNULL_END
