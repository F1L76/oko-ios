#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface OkoTensor : NSObject
@property(nonatomic, readonly) NSData *values;
@property(nonatomic, readonly) NSArray<NSNumber *> *shape;
@end

/// Single-input, first-output float32 session for the fixed-size YOLO exports.
@interface OkoModel : NSObject
- (instancetype)init NS_UNAVAILABLE;
- (nullable instancetype)initWithPath:(NSString *)path error:(NSError **)error;
@property(nonatomic, readonly) NSInteger side;
- (nullable OkoTensor *)run:(NSData *)input error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
