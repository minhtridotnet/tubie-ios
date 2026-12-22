#import <Foundation/Foundation.h>

// Metadata for a comment's image/GIF attachment. Nil means no attachment was advertised.
// A result with an empty URL still provides a placeholder for an unavailable image.
NSDictionary *TBCommentAttachmentMetadata(id surface);
