#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

FOUNDATION_EXPORT NSString * const LQCBackdropFilterDidAttachNotification;
FOUNDATION_EXPORT void LQCBackdropReloadParameters(void);

@interface LQCBackdropView : UIView
@property(nonatomic, copy) NSString *lqcFilterType;
@property(nonatomic, readonly) BOOL lqcFilterAttached;
- (instancetype)initWithFrame:(CGRect)frame;
- (instancetype)initWithFrame:(CGRect)frame filterType:(NSString *)filterType;
- (NSString *)lqcEffectiveFilterType;
- (void)applyFilters;
- (void)reapplyFilterForParameterReload;
- (void)lqcInvalidateFilterContents;
@end
