#import <Foundation/Foundation.h>

// Read SMC sensors (temperatures, fans, power) via IOKit.
// Read only: no privileged helper, no writes (fan control).
@interface SPSMC : NSObject
+ (instancetype)shared;
@property (readonly) BOOL isOpen;
// Float keys present on this Mac that start with one of the prefixes (e.g. @"Tp").
- (NSArray<NSString *> *)floatKeysWithPrefixes:(NSArray<NSString *> *)prefixes;
// Key value, NAN if missing or unreadable.
- (double)read:(NSString *)key;
@end
