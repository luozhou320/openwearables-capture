# Local connection lifecycle repair

Snapshot of the `open_earable_flutter` 2.5.0 source resolved by the existing
research build, including its current protocol support, assets and license.

`BleManager.connectToDevice` previously ignored the Future returned by
`UniversalBle.connect`. Asynchronous native errors and connection timeouts
therefore left its separate completer pending indefinitely. The local repair
forwards those failures, bounds link establishment plus service discovery,
cancels the native request after failure, and waits for cleanup before retry.
Phase logs distinguish radio connection from GATT setup and app initialization.

The app consumes this snapshot through a path override so the repair is
reproducible rather than an undocumented change in a temporary package cache.
