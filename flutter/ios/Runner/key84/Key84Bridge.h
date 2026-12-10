#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface Key84Bridge : NSObject

+ (void)initializeEngine;
+ (void)resetSession;
+ (void)setLanguageVietnamese:(BOOL)vietnamese;
+ (NSDictionary<NSString *, id> *)processChar:(NSString *)ch shift:(BOOL)shift;
+ (NSDictionary<NSString *, id> *)processBackspace;
+ (NSDictionary<NSString *, id> *)processEnter;

@end

NS_ASSUME_NONNULL_END
