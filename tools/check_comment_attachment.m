#import <Foundation/Foundation.h>
#import "TBCommentAttachment.h"

int main(void)
{
    @autoreleasepool {
        NSDictionary *surface = @{@"imageAttachmentViewModel": @{@"commentImageAttachmentViewModel": @{
            @"image": @{@"sources": @[
                @{@"url": @"https://media.example/large.gif", @"width": @640, @"height": @480},
                @{@"url": @"https://media.example/small.jpg?signature=example", @"width": @160, @"height": @120}]},
            @"animatedImage": @{@"sources": @[@{@"url": @"https://media.example/motion.gif"}]},
            @"accessibilityText": @"Happy dog"}}};
        NSDictionary *media = TBCommentAttachmentMetadata(surface);
        NSCAssert([media[@"name"] isEqual:@"Happy dog"], @"Keep the attachment's accessible name");
        NSCAssert([media[@"url"] isEqual:@"https://media.example/small.jpg?signature=example"], @"Prefer a small still source and preserve its signed query");
        NSCAssert([media[@"urls"] count] == 3 && [media[@"urls"][1] isEqual:@"https://media.example/motion.gif"], @"Try an alternative animated source if the still fails");
        NSCAssert([media[@"animatedURLs"] isEqual:@[@"https://media.example/motion.gif"]], @"Animation mode can prioritize the motion source");
        NSString *signedWebP = @"https://i.ytimg.com/c_exp/comment/fixture_webp_animated_original_aspect_ratio.webp?sqp=test&rs=signature";
        NSDictionary *webp = @{@"imageAttachmentViewModel": @{@"animatedImage": @{@"sources": @[@{@"url": signedWebP}]}}};
        NSCAssert([TBCommentAttachmentMetadata(webp)[@"url"] isEqual:signedWebP], @"Preserve signed animated WebP URLs exactly");

        NSDictionary *animated = @{@"imageAttachmentViewModel": @{@"animatedImage": @{@"sources": @[@{@"url": @"//media.example/motion.gif"}]}}};
        NSCAssert([TBCommentAttachmentMetadata(animated)[@"url"] isEqual:@"https://media.example/motion.gif"], @"An animated-only attachment can be decoded as a still preview");
        NSDictionary *unavailable = @{@"imageAttachmentViewModel": @{@"image": @{@"sources": @[@{@"url": @"file:///tmp/secret"}, @{@"url": @"https://user:pass@media.example/gif"}]}}};
        media = TBCommentAttachmentMetadata(unavailable);
        NSCAssert(media && ![media[@"url"] length], @"An unavailable attachment remains identifiable for its placeholder");
        NSCAssert(TBCommentAttachmentMetadata(@{@"tenorId": @"123"}), @"Keep a placeholder for a GIF advertised without media URLs");
        NSCAssert(!TBCommentAttachmentMetadata(@{@"author": @{@"image": @{@"sources": @[]}}}), @"Ordinary comments and author images are not attachments");
        NSCAssert(!TBCommentAttachmentMetadata([NSNull null]), @"Malformed metadata is harmless");
        NSLog(@"Comment attachment metadata fixtures passed");
    }
    return 0;
}
