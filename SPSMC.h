#import <Foundation/Foundation.h>

// Lettura dei sensori dell'SMC (temperature, ventole, potenza) via IOKit.
// Solo lettura: niente helper privilegiato, niente scrittura (controllo ventole).
@interface SPSMC : NSObject
+ (instancetype)shared;
@property (readonly) BOOL isOpen;
// Chiavi float presenti sul Mac che iniziano con uno dei prefissi (es. @"Tp").
- (NSArray<NSString *> *)floatKeysWithPrefixes:(NSArray<NSString *> *)prefixes;
// Valore della chiave, NAN se assente o illeggibile.
- (double)read:(NSString *)key;
@end
