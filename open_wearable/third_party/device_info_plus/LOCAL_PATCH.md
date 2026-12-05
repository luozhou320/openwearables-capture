# Local iOS SDK compatibility patch

Source: the published `device_info_plus` 13.2.0 package from pub.dev. The
upstream BSD license is preserved in `LICENSE`.

Xcode 16.2 / iOS SDK 18.2 cannot compile the direct call to
`NSProcessInfo.isiOSAppOnVision`, even inside the iOS 26.1 availability guard.
The only upstream source change resolves this public getter by selector,
checks its availability, and invokes it with its `BOOL` return signature.
The iOS 26.1 guard and default `false` value are retained. This preserves the
value on systems that implement the property, while compiling with older SDKs.

Apple API reference:
https://developer.apple.com/documentation/foundation/processinfo/isiosapponvision?language=objc

Remove this path override when the upstream package supports the selected
build SDK or the project's required Xcode version includes the declaration.
