#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Install only missing entry points, before the collection-view constructor runs.
// Some iOS 5 Foundation releases lack the public subscript/firstObject selectors.
static void TBAddMissing(Class cls, SEL destination, SEL implementation)
{
    if (class_getInstanceMethod(cls, destination)) return;
    Method method = class_getInstanceMethod(cls, implementation);
    class_addMethod(cls, destination, method_getImplementation(method), method_getTypeEncoding(method));
}

// The header declares the public selectors for the compiler. These separate
// categories install their implementations only when Foundation lacks them.
@implementation NSArray (TBEarlierFoundationInstaller)
+ (void)load
{
    TBAddMissing(self, @selector(firstObject), @selector(tb_firstObject));
    // NSArray and NSDictionary are class clusters. Dispatch to the concrete receiver
    // instead of copying the abstract base class implementation.
    TBAddMissing(self, @selector(objectAtIndexedSubscript:), @selector(tb_objectAtIndex:));
}
- (id)tb_objectAtIndex:(NSUInteger)index { return [self objectAtIndex:index]; }
- (id)tb_firstObject { return self.count ? [self objectAtIndex:0] : nil; }
@end

@implementation NSMutableArray (TBEarlierFoundationInstaller)
+ (void)load { TBAddMissing(self, @selector(setObject:atIndexedSubscript:), @selector(tb_setObject:atIndex:)); }
- (void)tb_setObject:(id)object atIndex:(NSUInteger)index
{
    if (index == self.count) [self addObject:object];
    else [self replaceObjectAtIndex:index withObject:object];
}
@end

@implementation NSDictionary (TBEarlierFoundationInstaller)
+ (void)load { TBAddMissing(self, @selector(objectForKeyedSubscript:), @selector(tb_objectForKey:)); }
- (id)tb_objectForKey:(id)key { return [self objectForKey:key]; }
@end

@implementation NSMutableDictionary (TBEarlierFoundationInstaller)
+ (void)load { TBAddMissing(self, @selector(setObject:forKeyedSubscript:), @selector(tb_setObject:forKey:)); }
- (void)tb_setObject:(id)object forKey:(id<NSCopying>)key
{
    if (object) [self setObject:object forKey:key];
    else [self removeObjectForKey:key];
}
@end
