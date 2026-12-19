// SPDX-License-Identifier: AGPL-3.0-or-later
#import "FolderPicker.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// LiveContainer's DocumentPicker.m exchanges this selector with UIKit's
// initializer and replaces [.folder] with [.item, .folder]. The mixed picker
// navigates into folders instead of offering Open for the current folder.
@interface UIDocumentPickerViewController (MyPinsLiveContainer)
- (instancetype)hook_initForOpeningContentTypes:(NSArray<UTType *> *)types
                                        asCopy:(BOOL)copy __attribute__((objc_method_family(init)));
@end

UIDocumentPickerViewController *MyPinsFolderPicker(void) {
    Class picker = UIDocumentPickerViewController.class;
    Method original = class_getInstanceMethod(picker, @selector(initForOpeningContentTypes:asCopy:));
    Method alias = class_getInstanceMethod(picker, @selector(hook_initForOpeningContentTypes:asCopy:));
    Dl_info image;
    const char *framework = class_getImageName(picker);
    // Use the alias only if it is the system implementation. No method
    // replacements or changes to the host. Files still grants access.
    if (alias && original && framework &&
        strcmp(method_getTypeEncoding(original), method_getTypeEncoding(alias)) == 0 &&
        dladdr((const void *)method_getImplementation(alias), &image) && image.dli_fname &&
        strcmp(framework, image.dli_fname) == 0) {
        return [[UIDocumentPickerViewController alloc] hook_initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
    }
    return [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
}
