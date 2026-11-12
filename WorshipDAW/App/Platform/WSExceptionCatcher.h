// Atrapa excepciones de Objective-C (por ejemplo de AVAudioEngine al conectar nodos) para que no
// atraviesen código Swift: si lo hacen, la app queda en un estado inestable y puede colgarse o cerrarse.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface WSExceptionCatcher : NSObject
/// Ejecuta el bloque; si lanza una excepción, la devuelve como NSError (y devuelve NO).
+ (BOOL)tryBlock:(NS_NOESCAPE void (^)(void))block error:(NSError *_Nullable *_Nullable)error
    NS_SWIFT_NAME(perform(_:));
@end

NS_ASSUME_NONNULL_END
