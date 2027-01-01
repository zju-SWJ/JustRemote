# Function Registry (AST Auto-Maintained)

Generated from Swift compiler AST (`swiftc -parse-as-library -dump-parse`) by `scripts/ast_audit.py`.
Before adding a new helper or handler, check this registry and the duplicate-name watchlist to reuse existing code.

- Total functions: **1472**
- macOS: **749** | iOS: **723**

## Cross-File Reuse Watchlist

| Platform | Function | Files |
| :--- | :--- | :--- |
| macOS | `refreshTargets` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift`, `RemoteEngine.swift` |
| macOS | `selectTarget` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift`, `RemoteEngine.swift` |
| macOS | `setAudioEnabled` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift`, `RemoteEngine.swift` |
| iOS | `dismantleUIViewController` | `HoverMacBookDeck.swift`, `QRScannerView.swift`, `RemoteCanvasContainer.swift` |
| macOS | `activate` | `AppSwitcher.swift`, `InputInjector.swift`, `WebSocketServer.swift` |
| macOS | `disable` | `PrivacyCurtainController.swift`, `VirtualDisplayManager.swift`, `VirtualMicBridge.swift` |
| macOS | `displayName` | `L10n.swift`, `AppSwitcher.swift`, `HostNotice.swift` |
| macOS | `focusWindowIfNeeded` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift` |
| macOS | `latestFrame` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift` |
| macOS | `setExcludedWindowIDs` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift` |
| macOS | `setShowsCursor` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift` |
| macOS | `syncLiveBounds` | `CaptureManager.swift`, `MockCaptureProvider.swift`, `ProtocolModels.swift` |
| iOS | `attach` | `JustRemoteiOSApp.swift`, `NativeKeyboardInputView.swift` |
| iOS | `contains` | `HostStore.swift`, `RemoteClient.swift` |
| iOS | `deleteBiometricPassword` | `HostStore.swift`, `KeychainStore.swift` |
| iOS | `displayName` | `HostStore.swift`, `L10n.swift` |
| iOS | `hasBiometricPassword` | `HostStore.swift`, `KeychainStore.swift` |
| iOS | `loadBiometricPassword` | `HostStore.swift`, `KeychainStore.swift` |
| iOS | `loadView` | `HoverMacBookDeck.swift`, `RemoteCanvasContainer.swift` |
| iOS | `replace` | `RemoteClient.swift`, `NativeKeyboardInputView.swift` |
| iOS | `saveBiometricPassword` | `HostStore.swift`, `KeychainStore.swift` |
| iOS | `sendAudioBinary` | `QUICTransportClient.swift`, `WebSocketTransportClient.swift` |
| iOS | `sendControlJSON` | `QUICTransportClient.swift`, `WebSocketTransportClient.swift` |
| iOS | `trigger` | `MacGestureEngine.swift`, `FloatingQuickDock.swift` |
| macOS | `click` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `constantTimeEqual` | `E2EESession.swift`, `QUICWire.swift` |
| macOS | `discardPendingCrisp` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `disconnectClient` | `RemoteEngine.swift`, `WebSocketServer.swift` |
| macOS | `enable` | `PrivacyCurtainController.swift`, `VirtualMicBridge.swift` |
| macOS | `encodeHeader` | `QUICWire.swift`, `WebSocketServer.swift` |
| macOS | `encodeLosslessDirtyRectPatch` | `FrameCodec.swift`, `ProtocolModels.swift` |
| macOS | `encodeViewportCrisp` | `FrameCodec.swift`, `ProtocolModels.swift` |
| macOS | `evaluate` | `InputFocusProbe.swift`, `PrivacyCurtainController.swift` |
| macOS | `handleAuthResponse` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `injectPrompt` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `isInternalClipboardChangeCount` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `keyCombo` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `keyDown` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `keyUp` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `logicalBounds` | `CaptureManager.swift`, `MockCaptureProvider.swift` |
| macOS | `markClosed` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `mouseDown` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `mouseUp` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `moveMouse` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `noteUserInput` | `CaptureManager.swift`, `ProtocolModels.swift` |
| macOS | `pairingURL` | `AuthStore.swift`, `RemoteEngine.swift` |
| macOS | `recordActivity` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `recordRTT` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `releaseAllInputs` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `restoreAll` | `VirtualDisplayManager.swift`, `WindowFocusManager.swift` |
| macOS | `scroll` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `sendBinary` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `sendBinaryWithOutcome` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `sendPing` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `sendText` | `QUICServer.swift`, `WebSocketServer.swift` |
| macOS | `targetExists` | `CaptureManager.swift`, `MockCaptureProvider.swift` |
| macOS | `translateUIDToDeviceID` | `AudioEncoder.swift`, `VirtualMicBridge.swift` |
| macOS | `transportLabel` | `L10n.swift`, `AudioEncoder.swift` |
| macOS | `typePassword` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `updateTargetBounds` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `writeClipboard` | `InputInjector.swift`, `ProtocolModels.swift` |
| macOS | `writeClipboardImage` | `InputInjector.swift`, `ProtocolModels.swift` |

## Full Function Index

### `ios/JustRemoteiOS/App/JustRemoteiOSApp.swift` (6)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `PointerLockCoordinator` | `attach(rootViewController:)` | `internal` | 5 |
| `JustRemoteAppDelegate` | `application(_:configurationForConnecting:options:)` | `internal` | 9 |
| `JustRemoteSceneDelegate` | `scene(_:willConnectTo:options:)` | `internal` | 26 |
| `JustRemoteSceneDelegate` | `scene(_:openURLContexts:)` | `internal` | 6 |
| `JustRemoteSceneDelegate` | `sceneDidBecomeActive(_:)` | `internal` | 8 |
| `JustRemoteSceneDelegate` | `sceneDidEnterBackground(_:)` | `internal` | 5 |

### `ios/JustRemoteiOS/Core/AudioPlayer.swift` (18)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `ADTSFrameParser (static)` | `parseFrames(from:)` | `public` | 25 |
| `AudioPlayer` | `activatePiPAudioSession(forcePlaybackCategory:completion:)` | `public` | 6 |
| `AudioPlayer` | `start()` | `public` | 1 |
| `AudioPlayer` | `stop(deactivateSession:)` | `public` | 1 |
| `AudioPlayer` | `suspendSynchronouslyForDictation()` | `public` | 1 |
| `AudioPlayer` | `setMuted(_:)` | `public` | 7 |
| `AudioPlayer` | `enqueueADTS(_:)` | `public` | 6 |
| `AudioPlayer (static)` | `canStartPlayerNode(engineRunning:isGraphConfigured:)` | `public` | 3 |
| `AudioPlayer (static)` | `shouldPreserveRecordCategory(currentCategory:forcePlaybackCategory:)` | `public` | 3 |
| `AudioPlayer` | `handleAudioSessionInterruption(type:options:)` | `private` | 20 |
| `AudioPlayer` | `ensurePlayingLocked()` | `private` | 10 |
| `AudioPlayer` | `resetScheduledBuffers()` | `private` | 3 |
| `AudioPlayer` | `recoverEngineAfterRouteOrConfigChange()` | `private` | 15 |
| `AudioPlayer` | `startLocked(sampleRate:channels:)` | `private` | 13 |
| `AudioPlayer` | `stopLocked(deactivateSession:)` | `private` | 9 |
| `AudioPlayer` | `configureConverterLocked(sampleRate:channels:)` | `private` | 22 |
| `AudioPlayer` | `decodeAndScheduleLocked(_:)` | `private` | 33 |
| `AudioPlayer` | `configureAudioSessionLocked(active:forcePlaybackCategory:)` | `private` | 16 |

### `ios/JustRemoteiOS/Core/AudioSessionLifecycle.swift` (7)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `AudioSessionLifecycle (static)` | `activateRecordSession(mode:preferMaxInputGain:)` | `public` | 11 |
| `AudioSessionLifecycle (static)` | `isRecoverableRouteChange(_:)` | `public` | 6 |
| `AudioSessionLifecycle (static)` | `installRealtimeAudioTap(on:bufferSize:format:handler:)` | `public` | 11 |
| `AudioSessionLifecycle.RecordSessionLease` | `markActivated()` | `public` | 1 |
| `AudioSessionLifecycle.RecordSessionLease` | `consumeRestoreNeeded(restoreAudioSession:)` | `public` | 5 |
| `AudioSessionLifecycle.ObserverBag` | `observe(engine:queue:onInterruption:onRouteChange:onEngineConfigChange:)` | `public` | 34 |
| `AudioSessionLifecycle.ObserverBag` | `removeAll()` | `public` | 4 |

### `ios/JustRemoteiOS/Core/BonjourBrowser.swift` (11)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `BonjourBrowser` | `start()` | `public` | 45 |
| `BonjourBrowser` | `stop()` | `public` | 11 |
| `BonjourBrowser` | `refresh()` | `public` | 4 |
| `BonjourBrowser (static)` | `extractSnapshot(from:)` | `private` | 21 |
| `BonjourBrowser` | `reconcile(snapshots:)` | `private` | 36 |
| `BonjourBrowser` | `resolveAndVerify(snapshot:)` | `private` | 35 |
| `BonjourBrowser (static)` | `resolveEndpoint(_:queue:)` | `private` | 38 |
| `BonjourBrowser (static)` | `cleanResolvedHost(_:)` | `private` | 15 |
| `BonjourBrowser (static)` | `formatBaseURL(host:port:)` | `private` | 6 |
| `BonjourBrowser (static)` | `verifyPing(baseURL:session:)` | `private` | 20 |
| `ResolutionStateBox` | `finish(_:)` | `internal` | 9 |

### `ios/JustRemoteiOS/Core/ConnectMacIntent.swift` (3)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `ConnectMacIntent (static)` | `consumePendingConnectRequest()` | `public` | 5 |
| `ConnectMacIntent (static)` | `clearPendingConnectRequest()` | `public` | 3 |
| `ConnectMacIntent` | `perform()` | `public` | 5 |

### `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` (20)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `HardwareVideoDecoder` | `invalidateCrispBacking(upToFrameId:)` | `public` | 7 |
| `HardwareVideoDecoder` | `reset(clearParameterSets:)` | `public` | 12 |
| `HardwareVideoDecoder` | `decode(frame:)` | `public` | 30 |
| `HardwareVideoDecoder (static)` | `scanAnnexBNALURanges(baseAddress:count:)` | `public` | 21 |
| `HardwareVideoDecoder (static)` | `extractAnnexBNALUs(from:)` | `public` | 8 |
| `HardwareVideoDecoder (static)` | `decodeCrispImage(from:encoding:)` | `private` | 3 |
| `HardwareVideoDecoder` | `createSampleBuffer(fromAnnexB:encoding:isKeyframeHint:)` | `public` | 76 |
| `HardwareVideoDecoder (static)` | `buildSinglePassSampleBuffer(sourcePointer:sampleRanges:totalPayloadBytes:formatDescription:pts:isKeyframe:)` | `private` | 52 |
| `HardwareVideoDecoder (static)` | `nextHostPresentationTime(last:)` | `private` | 8 |
| `HardwareVideoDecoder (static)` | `makeSRGBFullRangeColorExtensions()` | `private` | 8 |
| `HardwareVideoDecoder (static)` | `makeH264FormatDescription(ptr:parameterRanges:)` | `private` | 21 |
| `HardwareVideoDecoder (static)` | `makeHEVCFormatDescription(ptr:parameterRanges:)` | `private` | 11 |
| `HardwareVideoDecoder (static)` | `parameterSetsEqual(_:ptr:ranges:)` | `private` | 8 |
| `HardwareVideoDecoder (static)` | `warmUpHardwareDecodeCapabilities()` | `public` | 4 |
| `HardwareVideoDecoder (static)` | `hardwareDecodeCapabilities()` | `public` | 9 |
| `HardwareVideoDecoder (static)` | `probeHEVCHardwareDecode(annexBBase64:)` | `public` | 29 |
| `HardwareVideoDecoder (static)` | `readBE32(_:at:)` | `private` | 3 |
| `HardwareVideoDecoder (static)` | `decodeQOILZFSE(from:)` | `public` | 18 |
| `HardwareVideoDecoder (static)` | `decodeQOI(_:)` | `private` | 68 |
| `HardwareVideoDecoder (static)` | `decodeImage(from:)` | `public` | 5 |

### `ios/JustRemoteiOS/Core/HostStore.swift` (53)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `SavedMacHost (static)` | `normalizePreferredZoomScale(_:)` | `public` | 3 |
| `SavedMacHost (static)` | `normalizeBaseURL(_:)` | `public` | 10 |
| `QuickDockItem` | `localizedTitle(in:)` | `public` | 1 |
| `QuickDockItem (static)` | `customShortcut(id:title:symbol:key:code:modifiers:)` | `public` | 4 |
| `CapsuleActionID` | `localizedTitle(in:shortcutLookup:)` | `public` | 21 |
| `CapsuleActionID` | `systemImage(isActive:)` | `public` | 21 |
| `CapsuleActionListHelper (static)` | `hiddenItems(active:allShortcuts:)` | `internal` | 4 |
| `CapsuleActionListHelper (static)` | `moveElements(in:fromOffsets:toOffset:)` | `internal` | 7 |
| `CapsuleActionListHelper (static)` | `insert(_:into:at:)` | `internal` | 3 |
| `CapsuleLayoutConfig` | `contains(_:)` | `public` | 1 |
| `CapsuleLayoutConfig` | `hiddenItems(allShortcuts:)` | `public` | 3 |
| `CapsuleLayoutConfig` | `moveToCollapsed(_:at:)` | `public` | 13 |
| `CapsuleLayoutConfig` | `moveToExpanded(_:at:)` | `public` | 5 |
| `CapsuleLayoutConfig` | `hide(_:)` | `public` | 5 |
| `CapsuleLayoutConfig` | `reorderCollapsed(fromOffsets:toOffset:)` | `public` | 3 |
| `CapsuleLayoutConfig` | `reorderExpanded(fromOffsets:toOffset:)` | `public` | 3 |
| `CapsuleLayoutConfig` | `pruneDeletedShortcut(_:)` | `public` | 4 |
| `CapsuleLayoutConfig` | `resetToDefault()` | `public` | 1 |
| `CapsuleLayoutConfig` | `normalizeInvariants()` | `private` | 10 |
| `TouchBarLayoutConfig` | `contains(_:)` | `public` | 1 |
| `TouchBarLayoutConfig` | `hiddenItems(allShortcuts:)` | `public` | 3 |
| `TouchBarLayoutConfig` | `add(_:at:)` | `public` | 3 |
| `TouchBarLayoutConfig` | `remove(_:)` | `public` | 3 |
| `TouchBarLayoutConfig` | `reorder(fromOffsets:toOffset:)` | `public` | 3 |
| `TouchBarLayoutConfig` | `pruneDeletedShortcut(_:)` | `public` | 1 |
| `TouchBarLayoutConfig` | `resetToDefault()` | `public` | 1 |
| `TouchBarLayoutConfig` | `normalizeInvariants()` | `private` | 6 |
| `TouchInputMode` | `displayName(in:)` | `public` | 3 |
| `TouchInputMode` | `modeBadgeText(in:)` | `public` | 3 |
| `ViewDisplayMode` | `displayName(in:)` | `public` | 3 |
| `ViewDisplayMode` | `modeBadgeText(in:)` | `public` | 1 |
| `UserPreferences` | `resolveCapsuleShortcut(id:)` | `public` | 3 |
| `PairingURLParser (static)` | `parse(_:)` | `public` | 27 |
| `PairingURLParser` | `q(_:)` | `internal` | 3 |
| `PairingURLParser (static)` | `isTailscaleHost(_:)` | `public` | 5 |
| `HostStore` | `importPairingURL(_:)` | `public` | 1 |
| `HostStore` | `upsertHost(_:)` | `public` | 23 |
| `HostStore` | `updateHostMetadata(id:from:)` | `public` | 16 |
| `HostStore` | `updatePreferredZoomScale(_:for:)` | `public` | 6 |
| `HostStore` | `removeHost(id:)` | `public` | 5 |
| `HostStore` | `hasBiometricPassword(for:)` | `public` | 1 |
| `HostStore` | `saveBiometricPassword(_:for:)` | `public` | 3 |
| `HostStore` | `deleteBiometricPassword(for:)` | `public` | 3 |
| `HostStore` | `loadBiometricPassword(for:reason:)` | `public` | 3 |
| `HostStore` | `addCustomQuickItem(_:)` | `public` | 1 |
| `HostStore` | `removeCustomQuickItem(id:)` | `public` | 4 |
| `HostStore` | `updateCapsuleLayout(_:)` | `public` | 1 |
| `HostStore` | `resetCapsuleLayout()` | `public` | 1 |
| `HostStore` | `updateTouchBarLayout(_:)` | `public` | 1 |
| `HostStore` | `resetTouchBarLayout()` | `public` | 1 |
| `HostStore` | `sharesAnyEndpoint(_:_:)` | `private` | 3 |
| `HostStore` | `persistHosts()` | `private` | 7 |
| `HostStore` | `persistPreferences()` | `private` | 3 |

### `ios/JustRemoteiOS/Core/KeychainStore.swift` (21)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `<top-level>` | `save(token:account:)` | `internal` | 1 |
| `<top-level>` | `load(account:)` | `internal` | 1 |
| `<top-level>` | `delete(account:)` | `internal` | 1 |
| `<top-level>` | `saveBiometricPassword(_:forHostID:)` | `internal` | 1 |
| `<top-level>` | `hasBiometricPassword(forHostID:)` | `internal` | 1 |
| `<top-level>` | `loadBiometricPassword(forHostID:reason:)` | `internal` | 1 |
| `<top-level>` | `deleteBiometricPassword(forHostID:)` | `internal` | 1 |
| `BiometricKind` | `unlockTitle(in:)` | `public` | 7 |
| `BiometricKind` | `setupUnlockTitle(in:)` | `public` | 7 |
| `BiometricKind` | `keychainNotice(in:)` | `public` | 10 |
| `BiometricKind` | `authReason(hostName:in:)` | `public` | 10 |
| `BiometricKind` | `failureToast(in:)` | `public` | 7 |
| `KeychainStore (static)` | `currentBiometricKind()` | `public` | 15 |
| `KeychainStore` | `save(token:account:)` | `public` | 34 |
| `KeychainStore` | `load(account:)` | `public` | 18 |
| `KeychainStore` | `delete(account:)` | `public` | 8 |
| `KeychainStore` | `biometricAccount(for:)` | `private` | 3 |
| `KeychainStore` | `saveBiometricPassword(_:forHostID:)` | `public` | 33 |
| `KeychainStore` | `hasBiometricPassword(forHostID:)` | `public` | 15 |
| `KeychainStore` | `loadBiometricPassword(forHostID:reason:)` | `public` | 31 |
| `KeychainStore` | `deleteBiometricPassword(forHostID:)` | `public` | 8 |

### `ios/JustRemoteiOS/Core/L10n.swift` (4)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `AppLanguage` | `displayName(in:)` | `public` | 10 |
| `L10n (static)` | `hostMessage(_:language:)` | `internal` | 3 |
| `L10n (static)` | `serverError(_:language:)` | `internal` | 10 |
| `L10n (static)` | `tr(_:_:language:)` | `public` | 3 |

### `ios/JustRemoteiOS/Core/MacGestureEngine.swift` (27)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `HapticFeedback (static)` | `prepare()` | `public` | 4 |
| `HapticFeedback (static)` | `trigger(_:)` | `public` | 12 |
| `HapticFeedback (static)` | `light()` | `public` | 1 |
| `HapticFeedback (static)` | `medium()` | `public` | 1 |
| `HapticFeedback (static)` | `rigid()` | `public` | 1 |
| `HapticFeedback (static)` | `soft()` | `public` | 1 |
| `HapticFeedback (static)` | `selection()` | `public` | 1 |
| `MacGestureEngine` | `applyPreferences(_:)` | `public` | 3 |
| `MacGestureEngine` | `syncRemoteCursor(nx:ny:)` | `public` | 3 |
| `MacGestureEngine` | `beginHoldDrag()` | `public` | 12 |
| `MacGestureEngine` | `touchesBegan(_:)` | `public` | 45 |
| `MacGestureEngine` | `touchesMoved(_:)` | `public` | 146 |
| `MacGestureEngine` | `touchesEnded(_:)` | `public` | 71 |
| `MacGestureEngine` | `touchesCancelled(_:)` | `public` | 10 |
| `MacGestureEngine` | `tickMomentum(dt:)` | `public` | 13 |
| `MacGestureEngine` | `resetGestureState()` | `private` | 3 |
| `MacGestureEngine` | `cancelActiveScrollIfNeeded(in:)` | `private` | 5 |
| `MacGestureEngine` | `reanchorMultiTouch(now:centroid:resetTouchStarts:)` | `private` | 8 |
| `MacGestureEngine` | `emitScroll(delta:direct:phase:dt:time:actions:)` | `private` | 9 |
| `MacGestureEngine` | `movePointer(delta:dt:actions:)` | `private` | 10 |
| `MacGestureEngine` | `resolveDirectPoint(_:)` | `private` | 7 |
| `MacGestureEngine` | `handlePinch(currentSpan:center:actions:)` | `private` | 5 |
| `MacGestureEngine` | `fireThreeFingerSwipe(dx:dy:actions:)` | `private` | 6 |
| `MacGestureEngine` | `currentCentroid()` | `private` | 5 |
| `MacGestureEngine` | `currentTwoFingerSpan()` | `private` | 4 |
| `MacGestureEngine` | `currentMeanRadius(around:)` | `private` | 3 |
| `MacGestureEngine` | `distance(_:_:)` | `private` | 1 |

### `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` (6)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `ANSIKeyMap (static)` | `mapASCII(_:)` | `public` | 27 |
| `ANSIKeyMap (static)` | `entry(forBaseCharacter:)` | `public` | 13 |
| `ANSIKeyMap (static)` | `keyForCode(_:)` | `public` | 9 |
| `ANSIKeyMap (static)` | `displayGlyph(key:code:isChinese:)` | `public` | 27 |
| `NativeKeyboardRouter (static)` | `route(committed:stickyModifiers:)` | `public` | 40 |
| `<top-level> (static)` | `mapASCIICharacter(_:)` | `public` | 3 |

### `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` (17)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `MicAudioPacketizer` | `reset()` | `public` | 1 |
| `MicAudioPacketizer` | `appendPCMBytes(_:timestampMs:)` | `public` | 25 |
| `PhoneMicGainStage` | `reset()` | `public` | 1 |
| `PhoneMicGainStage` | `nextGain(forRawPeak:)` | `public` | 9 |
| `PhoneMicGainStage (static)` | `softLimit(_:)` | `public` | 7 |
| `PhoneMicGainStage (static)` | `peakAmplitude(of:)` | `public` | 14 |
| `PhoneMicStreamer.CaptureState` | `reset()` | `internal` | 1 |
| `PhoneMicStreamer (static)` | `interruptionAction(type:isStreaming:isPaused:)` | `public` | 10 |
| `PhoneMicStreamer` | `start(language:onPacket:onError:onStarted:)` | `public` | 24 |
| `PhoneMicStreamer` | `stop(restoreAudioSession:)` | `public` | 13 |
| `PhoneMicStreamer` | `resumeIfPausedForInterruption()` | `public` | 5 |
| `PhoneMicStreamer` | `beginCapture(onPacket:)` | `private` | 43 |
| `PhoneMicStreamer` | `configureAndStartEngine(_:onPacket:)` | `private` | 23 |
| `PhoneMicStreamer` | `recoverCaptureAfterRouteChange(logTag:)` | `private` | 13 |
| `PhoneMicStreamer (static)` | `makeConverter(from:to:)` | `public` | 11 |
| `PhoneMicStreamer (static)` | `convertToPCMInt16(inputBuffer:converter:targetFormat:sampleRateRatio:gain:)` | `public` | 55 |
| `PhoneMicStreamer (static)` | `requestMicrophonePermission()` | `internal` | 8 |

### `ios/JustRemoteiOS/Core/ProtocolModels.swift` (11)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `JustRemoteProtocol (static)` | `clamp01(_:)` | `public` | 1 |
| `JustRemoteProtocol (static)` | `minLegibleBitrateBps(width:height:)` | `public` | 3 |
| `ViewportRect` | `clamped()` | `public` | 5 |
| `BinaryFrameParser (static)` | `readBE(_:_:)` | `private` | 5 |
| `BinaryFrameParser (static)` | `appendBE(_:to:)` | `private` | 4 |
| `BinaryFrameParser (static)` | `parse(_:)` | `public` | 24 |
| `BinaryFrameParser (static)` | `encode(header:payload:)` | `public` | 10 |
| `ServerMessage (static)` | `decode(from:)` | `public` | 1 |
| `ServerMessage (static)` | `decode(from:)` | `public` | 28 |
| `ServerMessage` | `d(_:_:)` | `internal` | 1 |
| `ClientMessageEncoder (static)` | `encodeJSON(_:)` | `public` | 3 |

### `ios/JustRemoteiOS/Core/QUICTransportClient.swift` (12)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `QUICTransportClient` | `start()` | `public` | 36 |
| `QUICTransportClient` | `sendControlJSON(_:completion:)` | `public` | 9 |
| `QUICTransportClient` | `sendAudioBinary(_:)` | `public` | 8 |
| `QUICTransportClient` | `flushQUICAudio(_:on:)` | `private` | 10 |
| `QUICTransportClient` | `cancel()` | `public` | 1 |
| `QUICTransportClient` | `closeQUIC()` | `private` | 12 |
| `QUICTransportClient` | `terminateQUIC(_:)` | `private` | 1 |
| `QUICTransportClient` | `openAllStreams(on:)` | `private` | 35 |
| `QUICTransportClient` | `receiveNextFrameHeader(on:role:)` | `private` | 17 |
| `QUICTransportClient` | `receiveExact(count:on:role:buffer:completion:)` | `private` | 22 |
| `QUICTransportClient` | `dispatchFrame(kind:payload:role:recvTimeUs:)` | `private` | 17 |
| `QUICTransportClient` | `handlePreAuthControlJSON(_:)` | `private` | 51 |

### `ios/JustRemoteiOS/Core/RemoteClient.swift` (138)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `<top-level>` | `snapshot()` | `internal` | 1 |
| `RemoteClient` | `cancelAllTouchInput()` | `public` | 1 |
| `RemoteClient.HotPathState` | `recordFrameForFPS(now:)` | `internal` | 8 |
| `RemoteClient.TaskBag` | `replace(_:operation:)` | `internal` | 3 |
| `RemoteClient.TaskBag` | `cancel(_:)` | `internal` | 1 |
| `RemoteClient.TaskBag` | `cancelAll(excluding:)` | `internal` | 3 |
| `RemoteClient.TaskBag` | `contains(_:)` | `internal` | 1 |
| `RemoteClient` | `setDirectVideoSampleHandler(_:)` | `public` | 3 |
| `RemoteClient.IncomingFileTransfer` | `closeHandle()` | `internal` | 1 |
| `RemoteClient.IncomingFileTransfer` | `cleanupFiles()` | `internal` | 1 |
| `RemoteClient` | `handleAutoLaunchIfNeeded()` | `public` | 4 |
| `RemoteClient` | `connectPrimaryHostFromIntent()` | `public` | 5 |
| `RemoteClient` | `connect(pairingURLString:)` | `public` | 7 |
| `RemoteClient` | `connectManual(baseURL:token:hostName:)` | `public` | 14 |
| `RemoteClient` | `connect(to:)` | `public` | 1 |
| `RemoteClient` | `connectInternal(to:isPendingUnpersisted:)` | `private` | 13 |
| `RemoteClient` | `savePreferredZoomScale(_:)` | `public` | 6 |
| `RemoteClient` | `preparePiPAudioSession(forcePlaybackCategory:)` | `public` | 8 |
| `RemoteClient` | `suspendAudioForDictation()` | `public` | 1 |
| `RemoteClient` | `resumeAudioAfterPhoneMicStart()` | `public` | 4 |
| `RemoteClient` | `restoreAudioAfterDictation()` | `public` | 5 |
| `RemoteClient` | `logDiagnostic(_:_:)` | `public` | 4 |
| `RemoteClient` | `disconnect()` | `public` | 8 |
| `RemoteClient` | `handleScenePhase(isActive:)` | `public` | 25 |
| `RemoteClient (static)` | `recoveryKeyframeCooldownSeconds(rttMs:)` | `public` | 3 |
| `RemoteClient` | `shouldRequestRecoveryKeyframe(nonce:)` | `private` | 7 |
| `RemoteClient` | `reportVideoRendererFailure(encoding:)` | `public` | 11 |
| `RemoteClient` | `confirmVideoFrameDisplayed(frameId:)` | `public` | 10 |
| `RemoteClient` | `beginLayoutAdaptation(expectedAspectRatio:)` | `public` | 4 |
| `RemoteClient (static)` | `shouldAcceptCrispTile(tileFrameId:isForced:lastBaseFrameId:lastVideoFrameId:hasActiveCrispTile:rttMs:)` | `public` | 12 |
| `RemoteClient (static)` | `displayAdaptationTimeoutSeconds(rttMs:)` | `public` | 3 |
| `RemoteClient` | `armDisplayAdaptation(reason:expectedAspectRatio:timeoutSeconds:)` | `private` | 13 |
| `RemoteClient` | `checkDisplayAdaptationComplete(frameId:)` | `private` | 11 |
| `RemoteClient` | `finishDisplayAdaptationImmediately()` | `private` | 5 |
| `RemoteClient` | `makeClientHelloMessage(hevc:hevc444:hevc42210:)` | `private` | 3 |
| `RemoteClient` | `negotiateH264Fallback()` | `private` | 8 |
| `RemoteClient (static)` | `clampVirtualDisplayLogicalSize(width:height:)` | `public` | 9 |
| `RemoteClient` | `setVirtualDisplay(enabled:width:height:scale:)` | `public` | 23 |
| `RemoteClient` | `setAudio(enabled:muteMac:)` | `public` | 5 |
| `RemoteClient` | `toggleAudioMute()` | `public` | 7 |
| `RemoteClient` | `setPhoneMicEnabled(_:switchDefault:)` | `public` | 17 |
| `RemoteClient` | `sendMicAudioFrame(_:)` | `public` | 3 |
| `RemoteClient` | `setAutoLockOnDisconnect(_:)` | `public` | 5 |
| `RemoteClient` | `setCursorVisible(_:)` | `public` | 5 |
| `RemoteClient` | `setPrivacyMode(enabled:)` | `public` | 5 |
| `RemoteClient` | `dismissPrivacyOverrideAlert()` | `public` | 1 |
| `RemoteClient` | `setPiPMode(_:)` | `public` | 4 |
| `RemoteClient` | `resetVideoPipelineForTargetSwitch()` | `private` | 6 |
| `RemoteClient` | `setViewDisplayMode(_:width:height:)` | `public` | 6 |
| `RemoteClient` | `selectTarget(_:)` | `public` | 4 |
| `RemoteClient` | `sendViewport(_:)` | `public` | 4 |
| `RemoteClient (static)` | `cursorEchoSuppressionWindow(rttMs:)` | `public` | 3 |
| `RemoteClient` | `sendPointer(nx:ny:updateLocalCursor:allowInObserveOnly:build:)` | `private` | 7 |
| `RemoteClient` | `sendMouseMove(nx:ny:)` | `public` | 1 |
| `RemoteClient` | `sendMouseDown(nx:ny:button:)` | `public` | 1 |
| `RemoteClient` | `sendMouseUp(nx:ny:button:)` | `public` | 1 |
| `RemoteClient` | `sendClick(nx:ny:button:clickCount:)` | `public` | 1 |
| `RemoteClient` | `sendRightClick(nx:ny:)` | `public` | 1 |
| `RemoteClient` | `sendScroll(nx:ny:dx:dy:phase:momentumPhase:)` | `public` | 3 |
| `RemoteClient` | `sendKeyEvent(_:key:code:modifiers:allowInObserveOnly:)` | `private` | 4 |
| `RemoteClient` | `sendKeyDown(key:code:modifiers:)` | `public` | 1 |
| `RemoteClient` | `sendKeyUp(key:code:modifiers:)` | `public` | 1 |
| `RemoteClient` | `sendKeyCombo(key:code:modifiers:)` | `public` | 1 |
| `RemoteClient` | `sendText(_:submit:)` | `public` | 4 |
| `RemoteClient` | `requestCrisp(viewport:)` | `public` | 1 |
| `RemoteClient` | `pasteClipboardToMac(_:)` | `public` | 5 |
| `RemoteClient` | `pasteImageToMac(_:)` | `public` | 11 |
| `RemoteClient` | `sendBiometricPassword(submit:)` | `public` | 12 |
| `RemoteClient` | `sendFileToMac(url:revealInFinder:)` | `public` | 50 |
| `RemoteClient (static)` | `isActionAllowedInObserveOnly(_:params:)` | `public` | 9 |
| `RemoteClient` | `sendAction(_:params:)` | `public` | 4 |
| `RemoteClient` | `dispatchGestureAction(_:)` | `public` | 19 |
| `RemoteClient` | `startConnectionAttempt(for:isReconnect:)` | `private` | 46 |
| `RemoteClient (static)` | `fileChunkPacingNanoseconds(rttMs:)` | `internal` | 3 |
| `RemoteClient (static)` | `isLocal(_:)` | `public` | 3 |
| `RemoteClient (static)` | `probeTimeoutSeconds(isLocal:isPureCellular:)` | `public` | 3 |
| `RemoteClient (static)` | `filteredProbeCandidates(_:isPureCellular:)` | `public` | 5 |
| `RemoteClient (static)` | `quicConnectTimeoutMilliseconds(isLocal:)` | `public` | 1 |
| `RemoteClient (static)` | `selectBestCandidate(candidates:preferLocal:isPureCellular:session:pingCache:)` | `private` | 9 |
| `RemoteClient (static)` | `selectBestCandidate(candidates:preferLocal:isPureCellular:lanGraceNanoseconds:probe:)` | `internal` | 37 |
| `RemoteClient (static)` | `probeCandidate(baseURL:timeout:session:)` | `private` | 8 |
| `RemoteClient` | `prepareTransportSessionState(token:)` | `private` | 7 |
| `RemoteClient` | `armConnectHelloTimeout(nonce:)` | `private` | 8 |
| `RemoteClient` | `recordNetworkActivity(nonce:)` | `private` | 3 |
| `RemoteClient` | `dispatchTransportText(_:nonce:)` | `private` | 6 |
| `RemoteClient` | `dispatchTransportBinary(_:role:recvTimeUs:nonce:)` | `private` | 8 |
| `RemoteClient` | `handleTransportAuthenticated(_:nonce:)` | `private` | 12 |
| `RemoteClient` | `handleTransportDisconnected(_:cause:fallbackToWS:nonce:)` | `private` | 32 |
| `RemoteClient` | `installAuthenticatedTransportEarly(_:nonce:)` | `private` | 5 |
| `RemoteClient` | `openQUICWithWebSocketFallback(candidate:hostAddress:quicPort:certSHA256:token:nonce:)` | `private` | 29 |
| `RemoteClient` | `openWebSocket(candidate:token:nonce:)` | `private` | 21 |
| `RemoteClient (static)` | `makeWebSocketParameters(isTLS:)` | `public` | 1 |
| `RemoteClient (static)` | `makeWebSocketURL(baseURL:transportHint:)` | `public` | 1 |
| `RemoteClient` | `startPingLoop(nonce:)` | `private` | 8 |
| `RemoteClient` | `sendClientHelloAndViewport()` | `private` | 6 |
| `RemoteClient` | `resetHotPathTransport(nonce:)` | `private` | 6 |
| `RemoteClient` | `handleTextMessage(_:nonce:)` | `internal` | 100 |
| `RemoteClient` | `sendControlDirect(_:nonce:)` | `private` | 5 |
| `RemoteClient` | `sendControlAwaitingProcessed(_:nonce:)` | `private` | 8 |
| `RemoteClient` | `sendAck(_:nowMs:decodeMs:recvTimeUs:nonce:)` | `private` | 4 |
| `RemoteClient` | `handleBinaryFrameOffMain(_:nonce:recvTimeUs:)` | `private` | 118 |
| `RemoteClient` | `handleConnectionFailure(reason:nonce:persistent:)` | `private` | 15 |
| `RemoteClient` | `armLivenessWatchdog(reason:)` | `private` | 14 |
| `RemoteClient` | `startNetworkPathMonitor()` | `private` | 8 |
| `RemoteClient` | `handleNetworkPath(satisfied:interfaces:)` | `internal` | 7 |
| `RemoteClient` | `scheduleOneShotQUICUpgrade(candidate:token:nonce:)` | `private` | 14 |
| `RemoteClient` | `sendControl(_:)` | `private` | 4 |
| `RemoteClient` | `tearDownSocket(clearState:)` | `private` | 28 |
| `RemoteClient` | `enterFailedState(_:persistent:autoDismissSeconds:)` | `internal` | 13 |
| `RemoteClient` | `dismissFailure(force:)` | `public` | 7 |
| `RemoteClient` | `showToast(_:_:)` | `internal` | 4 |
| `RemoteClient` | `showGestureBadge(_:)` | `public` | 4 |
| `RemoteClient (static)` | `parseArgument(_:from:)` | `private` | 3 |
| `RemoteClient (static)` | `quicCloseFailure(code:reason:)` | `internal` | 3 |
| `RemoteClient (static)` | `socketCloseFailure(_:reason:)` | `internal` | 11 |
| `RemoteClient` | `resolvePendingDiagnostics(_:)` | `private` | 4 |
| `RemoteClient (static)` | `encodingLabel(_:)` | `private` | 6 |
| `RemoteClient` | `buildDiagnosticReport(macReport:)` | `private` | 15 |
| `RemoteClient` | `persistCurrentDiagnostics(macReport:)` | `public` | 4 |
| `RemoteClient` | `exportDiagnosticReportFile(timeoutNanoseconds:)` | `public` | 13 |
| `RemoteClient` | `fetchDiagnosticReport(timeoutNanoseconds:)` | `public` | 3 |
| `RemoteClient (static)` | `sanitizeIncomingFileName(_:)` | `public` | 8 |
| `RemoteClient` | `applyClipboardFileOffer(_:)` | `public` | 8 |
| `RemoteClient` | `dismissMacFileOffer()` | `public` | 1 |
| `RemoteClient` | `fetchPendingMacFile()` | `public` | 4 |
| `RemoteClient` | `beginIncomingFileTransfer(for:sendRequest:)` | `public` | 20 |
| `RemoteClient` | `armIncomingFileTimeout(for:)` | `private` | 8 |
| `RemoteClient` | `clearReceivedMacFile()` | `public` | 6 |
| `RemoteClient` | `handleIncomingFileChunk(_:)` | `public` | 20 |
| `RemoteClient` | `handleIncomingFileResult(_:)` | `public` | 15 |
| `RemoteClient` | `abortIncomingFileTransfer(_:message:)` | `private` | 4 |
| `RemoteClient (static)` | `smoothedRTT(previous:sample:)` | `public` | 6 |
| `RemoteClient` | `recordRTTMs(_:)` | `private` | 5 |
| `RemoteClient` | `applyInputFocus(_:)` | `public` | 3 |
| `RemoteClient` | `applyPrivacyState(_:)` | `public` | 5 |
| `RemoteClient` | `applyScreenLockState(locked:isFreshConnect:)` | `public` | 4 |
| `RemoteClient` | `scheduleAutoUnlockIfNeeded()` | `private` | 12 |
| `RemoteClient (static)` | `preparePNGData(from:maxBytes:)` | `private` | 15 |

### `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` (25)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `VoiceDictationEngine.ActiveRecognitionSession` | `swapRequest(_:)` | `internal` | 6 |
| `VoiceDictationEngine.ActiveRecognitionSession` | `invalidate()` | `internal` | 6 |
| `VoiceDictationEngine (static)` | `locale(for:)` | `public` | 3 |
| `VoiceDictationEngine (static)` | `sanitizeTranscript(_:)` | `public` | 3 |
| `VoiceDictationEngine` | `start(language:onError:)` | `public` | 23 |
| `VoiceDictationEngine` | `finishAndCommit()` | `public` | 23 |
| `VoiceDictationEngine` | `stopAndCommit()` | `public` | 5 |
| `VoiceDictationEngine` | `cancel()` | `public` | 1 |
| `VoiceDictationEngine` | `beginRecognitionSession(language:generation:onError:)` | `private` | 64 |
| `VoiceDictationEngine` | `recoverAudioEngineAfterRouteChange(sessionBox:sessionGeneration:)` | `private` | 16 |
| `VoiceDictationEngine (static)` | `makeRecognitionRequest(for:)` | `private` | 6 |
| `VoiceDictationEngine` | `attachRecognitionTask(to:sessionGeneration:)` | `private` | 31 |
| `VoiceDictationEngine` | `rotateRecognitionRequestIfPossible(sessionBox:sessionGeneration:)` | `private` | 7 |
| `VoiceDictationEngine (static)` | `startRecognitionTask(recognizer:request:onResult:)` | `private` | 9 |
| `VoiceDictationEngine` | `resumeFinalWaiterIfNeeded()` | `private` | 3 |
| `VoiceDictationEngine` | `tearDownSession(clearTranscript:)` | `private` | 10 |
| `VoiceDictationEngine (static)` | `requestSpeechAuthorization()` | `private` | 7 |
| `VoiceTranscriptAccumulator` | `reset()` | `public` | 1 |
| `VoiceTranscriptAccumulator` | `commitCurrent()` | `public` | 5 |
| `VoiceTranscriptAccumulator` | `ingest(rawText:firstSegmentTimestamp:isFinal:now:)` | `public` | 22 |
| `VoiceTranscriptAccumulator (static)` | `join(_:_:)` | `public` | 8 |
| `VoiceTranscriptAccumulator (static)` | `isLikelyRevision(older:newer:wallClockGap:)` | `private` | 16 |
| `VoiceTranscriptAccumulator (static)` | `lcsLength(_:_:)` | `private` | 9 |
| `AudioTapBridge` | `replaceRequest(_:)` | `internal` | 1 |
| `AudioTapBridge` | `handle(_:)` | `internal` | 13 |

### `ios/JustRemoteiOS/Core/WakeOnLAN.swift` (3)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `WakeOnLAN (static)` | `normalizeMACAddress(_:)` | `public` | 20 |
| `WakeOnLAN (static)` | `buildMagicPacket(macAddress:)` | `public` | 12 |
| `WakeOnLAN (static)` | `sendMagicPacket(macAddress:broadcastAddress:port:)` | `public` | 47 |

### `ios/JustRemoteiOS/Core/WebSocketTransportClient.swift` (21)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `<top-level>` | `start()` | `internal` | 1 |
| `<top-level>` | `sendControlJSON(_:completion:)` | `internal` | 1 |
| `<top-level>` | `sendAudioBinary(_:)` | `internal` | 1 |
| `<top-level>` | `cancel()` | `internal` | 1 |
| `AudioFrameSendQueue` | `enqueue(_:)` | `public` | 9 |
| `AudioFrameSendQueue` | `completeInFlight()` | `public` | 4 |
| `AudioFrameSendQueue` | `reset()` | `public` | 1 |
| `WebSocketTransportClient (static)` | `makeParameters(isTLS:)` | `public` | 11 |
| `WebSocketTransportClient (static)` | `makeURL(baseURL:transportHint:)` | `public` | 8 |
| `WebSocketTransportClient (static)` | `closeCodeNumber(_:)` | `public` | 9 |
| `WebSocketTransportClient (static)` | `describeNWError(_:)` | `public` | 9 |
| `WebSocketTransportClient` | `start()` | `public` | 16 |
| `WebSocketTransportClient` | `sendControlJSON(_:completion:)` | `public` | 7 |
| `WebSocketTransportClient` | `sendAudioBinary(_:)` | `public` | 7 |
| `WebSocketTransportClient` | `cancel()` | `public` | 1 |
| `WebSocketTransportClient` | `sendSealed(opcode:plaintext:e2ee:on:id:completion:)` | `private` | 7 |
| `WebSocketTransportClient` | `flushWSAudio(_:e2ee:on:)` | `private` | 15 |
| `WebSocketTransportClient` | `receiveNextMessage(on:)` | `private` | 49 |
| `WebSocketTransportClient` | `handleHandshakeText(_:on:)` | `private` | 34 |
| `WebSocketTransportClient` | `closeWS()` | `private` | 9 |
| `WebSocketTransportClient` | `terminateWS(_:)` | `private` | 3 |

### `ios/JustRemoteiOS/UI/ControlSheets.swift` (9)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `SettingsSheetContent` | `connectionSummaryText(for:)` | `private` | 5 |
| `<top-level>` | `biometricPasswordSheet(isPresented:hostID:hostStore:language:)` | `internal` | 13 |
| `ConnectionStatusView (static)` | `formattedTransport(stats:fallbackTransport:wireProtocol:language:compact:)` | `internal` | 13 |
| `ConnectionStatusView (static)` | `formattedCodecName(_:)` | `internal` | 10 |
| `ConnectionStatusView (static)` | `formattedResolution(_:)` | `internal` | 4 |
| `ConnectionStatusView` | `msText(_:)` | `private` | 1 |
| `ConnectionStatusView` | `exportDiagnostics()` | `private` | 9 |
| `TouchAndGesturesSettingsView` | `rows(_:)` | `private` | 3 |
| `TouchAndGesturesSettingsView` | `section(_:items:)` | `private` | 12 |

### `ios/JustRemoteiOS/UI/DiscoveryView.swift` (6)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `DiscoveryView` | `openManualSheet()` | `private` | 1 |
| `DiscoveryView` | `statusNoticeSection(systemImage:text:textColor:retryLabel:onRetry:onDismiss:)` | `private` | 22 |
| `DiscoveryView` | `matches(saved:nearby:)` | `private` | 6 |
| `DiscoveryView` | `handleTapSavedHost(_:nearby:)` | `private` | 10 |
| `<top-level>` | `macIconName(for:)` | `private` | 8 |
| `ManualConnectSheet` | `handlePastedStrings(_:)` | `private` | 5 |

### `ios/JustRemoteiOS/UI/FloatingQuickDock.swift` (29)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `UnifiedFloatingPill (static)` | `collapsedLength(slotCount:)` | `internal` | 4 |
| `UnifiedFloatingPill (static)` | `expandedLength(buttonCount:)` | `internal` | 4 |
| `UnifiedFloatingPill (static)` | `mainLength(naturalLength:expanded:isVertical:in:)` | `internal` | 10 |
| `UnifiedFloatingPill` | `appPanel(in:beside:)` | `private` | 42 |
| `UnifiedFloatingPill` | `pillOrSliver(containerSize:)` | `private` | 7 |
| `UnifiedFloatingPill` | `pillSize(for:expanded:in:)` | `private` | 9 |
| `UnifiedFloatingPill` | `capsuleAxisContainer(isVertical:spacing:axisPadding:frameSize:needsScroll:content:)` | `private` | 17 |
| `UnifiedFloatingPill` | `tuckedEdgeSliver(containerSize:)` | `private` | 33 |
| `UnifiedFloatingPill` | `expandedPill(containerSize:)` | `private` | 21 |
| `UnifiedFloatingPill (static)` | `connectionHealth(isConnected:rttMs:isLowQualityLink:)` | `internal` | 6 |
| `UnifiedFloatingPill (static)` | `isLowQualityLink(stats:videoDimensions:hasActiveCrispTile:)` | `internal` | 12 |
| `UnifiedFloatingPill` | `capsuleActionButton(_:compact:isVertical:)` | `private` | 28 |
| `UnifiedFloatingPill` | `actionIconContent(for:compact:active:)` | `private` | 15 |
| `UnifiedFloatingPill` | `shortcutKeycapBadge(for:compact:isActive:)` | `private` | 13 |
| `UnifiedFloatingPill` | `trigger(_:fromExpanded:)` | `private` | 8 |
| `UnifiedFloatingPill` | `pillGesture(containerSize:)` | `private` | 43 |
| `UnifiedFloatingPill` | `center(for:in:)` | `private` | 17 |
| `UnifiedFloatingPill` | `clampedPosition(_:in:)` | `private` | 9 |
| `CapsuleActionPresentation (static)` | `isActive(_:client:hostStore:isVoiceListening:isNativeKeyboardActive:)` | `internal` | 13 |
| `CapsuleActionPresentation (static)` | `style(for:isActive:defaultColor:)` | `internal` | 9 |
| `CapsuleActionPresentation (static)` | `accessibilityValue(for:client:language:)` | `internal` | 6 |
| `CapsuleActionPresentation (static)` | `connectionStatusColor(client:)` | `internal` | 9 |
| `CustomizeCapsuleView (static)` | `addableItems(for:shortcuts:)` | `internal` | 3 |
| `CustomizeCapsuleView` | `addActionToTarget(_:fallbackToExpanded:)` | `private` | 13 |
| `CustomizeCapsuleView` | `rowIcon(for:)` | `private` | 12 |
| `CustomizeCapsuleView` | `displayTitle(for:)` | `private` | 3 |
| `CapsuleShortcutFormatter (static)` | `format(modifiers:glyph:)` | `internal` | 4 |
| `CapsuleShortcutFormatter (static)` | `badge(for:in:)` | `internal` | 8 |
| `LegacyEdgeTabChrome` | `body(content:)` | `internal` | 8 |

### `ios/JustRemoteiOS/UI/GlassSupport.swift` (28)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `FloatingCircleIconButton (static)` | `dismiss(accessibilityLabel:action:)` | `internal` | 4 |
| `FloatingCircleIconButton (static)` | `secondary(systemImage:foreground:accessibilityLabel:action:)` | `internal` | 4 |
| `FloatingCircleIconButton (static)` | `primary(systemImage:accessibilityLabel:action:)` | `internal` | 3 |
| `PlainTextFileActivityItemSource` | `activityViewControllerPlaceholderItem(_:)` | `internal` | 1 |
| `PlainTextFileActivityItemSource` | `activityViewController(_:itemForActivityType:)` | `internal` | 1 |
| `PlainTextFileActivityItemSource` | `activityViewController(_:subjectForActivityType:)` | `internal` | 1 |
| `ActivityShareSheet` | `makeUIViewController(context:)` | `internal` | 5 |
| `ActivityShareSheet` | `updateUIViewController(_:context:)` | `internal` | 1 |
| `<top-level>` | `adaptiveGlass(in:interactive:)` | `internal` | 7 |
| `<top-level>` | `floatingCapsuleBannerChrome()` | `internal` | 4 |
| `<top-level>` | `sheetCloseToolbar(isPresented:language:onClose:)` | `internal` | 9 |
| `<top-level>` | `sheetCancelConfirmToolbar(language:confirmLabel:confirmDisabled:onCancel:onConfirm:)` | `internal` | 11 |
| `HoldablePressControl` | `releaseIfHeld(cancelled:)` | `private` | 1 |
| `HingePostureObserver (static)` | `isTabletopPosture(isPartiallyOpen:creaseFrame:isLandscapeFallback:)` | `internal` | 4 |
| `HingePostureObserver` | `makeUIView(context:)` | `internal` | 3 |
| `HingePostureObserver` | `updateUIView(_:context:)` | `internal` | 1 |
| `HingePostureObserver.HingeObserverView` | `layoutSubviews()` | `internal` | 1 |
| `HingePostureObserver.HingeObserverView` | `installInteractionIfSupported()` | `internal` | 9 |
| `HingePostureObserver.HingeObserverView` | `evaluateAndReport()` | `private` | 8 |
| `MacCursorRenderer (static)` | `cursor(for:)` | `internal` | 4 |
| `MacCursorRenderer (static)` | `makePolygon(_:)` | `private` | 8 |
| `MacCursorRenderer (static)` | `makeLines(_:)` | `private` | 5 |
| `MacCursorRenderer (static)` | `render(shape:)` | `private` | 45 |
| `MacCursorRenderer` | `fillStroked(_:width:)` | `internal` | 3 |
| `MacCursorRenderer` | `doubleStroke(_:)` | `internal` | 3 |
| `MacCursorRenderer (static)` | `drawLayeredSymbol(fill:outline:pointSize:in:fillColor:outlineColor:cg:)` | `private` | 13 |
| `MacCursorRenderer` | `draw(_:tint:)` | `internal` | 5 |
| `MacCursorRenderer (static)` | `fingertipHotspot(in:pointSize:)` | `private` | 15 |

### `ios/JustRemoteiOS/UI/HoverMacBookDeck.swift` (41)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `HoverMacBookDeck` | `touchBarDynamicButton(for:)` | `private` | 36 |
| `HoverMacBookDeck` | `touchBarShortcutBadge(for:isHeld:)` | `private` | 7 |
| `HoverMacBookDeck` | `touchBarPill(systemImage:fill:foreground:pulse:accessibilityLabel:action:)` | `private` | 11 |
| `HoverMacBookDeck` | `sendKeyWithSticky(key:code:extraModifiers:preserveSticky:)` | `private` | 4 |
| `HoverMacBookDeck` | `releaseAllHeldModifiers(clearStickyAndFn:sendKeyUp:)` | `private` | 5 |
| `HoverModifierKeyPolicy` | `isModifierActive(_:)` | `internal` | 3 |
| `HoverModifierKeyPolicy` | `isKeyHighlighted(code:stickyModifier:isFn:)` | `internal` | 5 |
| `HoverModifierKeyPolicy` | `beginPress(_:at:)` | `internal` | 5 |
| `HoverModifierKeyPolicy` | `consumeForKeyCombo(extraModifiers:preserveSticky:)` | `internal` | 6 |
| `HoverModifierKeyPolicy` | `endPress(code:at:allowStickyToggle:)` | `internal` | 11 |
| `HoverModifierKeyPolicy` | `releaseAllHeld(clearStickyAndFn:)` | `internal` | 6 |
| `TouchBarPixelPet.Species` | `accessibilityTitle(in:)` | `internal` | 3 |
| `MacKeySpec (static)` | `ansi(_:weight:)` | `internal` | 5 |
| `MacBookANSIKeyboard` | `keyView(for:width:rowHeight:)` | `private` | 39 |
| `MacBookANSIKeyboard` | `spokenLabel(for:)` | `private` | 6 |
| `MacBookANSIKeyboard` | `primaryTitle(for:)` | `private` | 10 |
| `MacBookANSIKeyboard` | `secondaryLegend(for:)` | `private` | 4 |
| `MacBookANSIKeyboard` | `isKeyActive(_:)` | `private` | 8 |
| `MacBookANSIKeyboard` | `isFunctionKey(_:)` | `private` | 6 |
| `MacBookANSIKeyboard` | `isSpaceKey(_:)` | `private` | 1 |
| `MacBookANSIKeyboard` | `handleModifierPressChange(_:isDown:allowStickyToggle:)` | `private` | 11 |
| `MacBookANSIKeyboard` | `handleKeyTap(_:haptic:preserveSticky:)` | `private` | 23 |
| `MacKeycapButton` | `renderedKeycap(isPressed:)` | `private` | 7 |
| `MacKeycapStyle` | `makeBody(configuration:)` | `internal` | 3 |
| `MacKeycapSurface` | `body(content:)` | `internal` | 22 |
| `ForceTouchTrackpadView` | `makeUIViewController(context:)` | `internal` | 6 |
| `ForceTouchTrackpadView` | `updateUIViewController(_:context:)` | `internal` | 6 |
| `ForceTouchTrackpadView (static)` | `dismantleUIViewController(_:coordinator:)` | `internal` | 3 |
| `ForceTouchTrackpadViewController` | `loadView()` | `internal` | 1 |
| `ForceTouchTrackpadViewController` | `viewWillDisappear(_:)` | `internal` | 1 |
| `ForceTouchTrackpadSurface` | `detachTrackpadCallbacks()` | `internal` | 1 |
| `ForceTouchTrackpadSurface` | `layoutSubviews()` | `internal` | 1 |
| `ForceTouchTrackpadSurface` | `applyTheme(isDark:)` | `internal` | 8 |
| `ForceTouchTrackpadSurface` | `syncTrackpadPreferences(_:)` | `internal` | 4 |
| `ForceTouchTrackpadSurface` | `syncTrackpadCursor(_:)` | `internal` | 1 |
| `ForceTouchTrackpadSurface` | `cancelTrackpadInput()` | `internal` | 1 |
| `ForceTouchTrackpadSurface` | `touchesBegan(_:with:)` | `internal` | 5 |
| `ForceTouchTrackpadSurface` | `touchesMoved(_:with:)` | `internal` | 3 |
| `ForceTouchTrackpadSurface` | `touchesEnded(_:with:)` | `internal` | 3 |
| `ForceTouchTrackpadSurface` | `touchesCancelled(_:with:)` | `internal` | 3 |
| `ForceTouchTrackpadSurface` | `updateSheen(at:)` | `private` | 8 |

### `ios/JustRemoteiOS/UI/NativeKeyboardInputView.swift` (38)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `NativeKeyboardInputView` | `makeCoordinator()` | `internal` | 1 |
| `NativeKeyboardInputView` | `bindDraftCallback(to:)` | `private` | 10 |
| `NativeKeyboardInputView` | `makeUIView(context:)` | `internal` | 16 |
| `NativeKeyboardInputView` | `updateUIView(_:context:)` | `internal` | 24 |
| `NativeKeyboardInputView (static)` | `fittedSize(for:textView:)` | `internal` | 6 |
| `NativeKeyboardInputView` | `sizeThatFits(_:uiView:context:)` | `internal` | 6 |
| `NativeKeyboardInputView (static)` | `dismantleUIView(_:coordinator:)` | `internal` | 4 |
| `NativeKeyboardInputView.Coordinator` | `attach(textView:)` | `internal` | 7 |
| `NativeKeyboardInputView.Coordinator` | `toggleModifier(_:)` | `internal` | 5 |
| `NativeKeyboardInputView.Coordinator` | `sendAccessoryKey(key:code:)` | `internal` | 3 |
| `NativeKeyboardInputView.Coordinator` | `handleEmptyBackspace()` | `internal` | 1 |
| `NativeKeyboardInputView.Coordinator` | `sendReturnDirect()` | `private` | 1 |
| `NativeKeyboardInputView.Coordinator` | `emitKeyCombo(key:code:modifiers:)` | `private` | 3 |
| `NativeKeyboardInputView.Coordinator` | `commitDraft(submit:)` | `internal` | 8 |
| `NativeKeyboardInputView.Coordinator` | `clearDraft()` | `internal` | 1 |
| `NativeKeyboardInputView.Coordinator` | `dismissKeyboard()` | `internal` | 5 |
| `NativeKeyboardInputView.Coordinator` | `clearStickyModifiers()` | `internal` | 4 |
| `NativeKeyboardInputView.Coordinator` | `triggerBiometricUnlock()` | `internal` | 3 |
| `NativeKeyboardInputView.Coordinator` | `textViewDidEndEditing(_:)` | `internal` | 6 |
| `NativeKeyboardInputView.Coordinator` | `interceptStickyShortcutIfNeeded(_:)` | `internal` | 12 |
| `NativeKeyboardInputView.Coordinator` | `textView(_:shouldChangeTextIn:replacementText:)` | `internal` | 11 |
| `NativeKeyboardInputView.Coordinator` | `textViewDidChange(_:)` | `internal` | 1 |
| `NativeKeyboardInputView.Coordinator` | `notifyDraftChanged(_:)` | `internal` | 6 |
| `NativeKeyboardInputView.Coordinator` | `clearBuffer(_:)` | `internal` | 5 |
| `NativeKeyboardInputView.Coordinator (static)` | `hasNonEmptyMarkedText(in:)` | `internal` | 3 |
| `RemoteNativeTextView` | `insertText(_:)` | `internal` | 1 |
| `RemoteNativeTextView` | `replace(_:withText:)` | `internal` | 1 |
| `RemoteNativeTextView` | `unmarkText()` | `internal` | 1 |
| `RemoteNativeTextView` | `setMarkedText(_:selectedRange:)` | `internal` | 14 |
| `RemoteNativeTextView` | `deleteBackward()` | `internal` | 7 |
| `MacKeyboardAccessoryBar (static)` | `keyGroup(for:)` | `internal` | 3 |
| `MacKeyboardAccessoryBar (static)` | `actionKeys(for:)` | `internal` | 24 |
| `MacKeyboardAccessoryBar` | `setupUI()` | `private` | 66 |
| `MacKeyboardAccessoryBar` | `rebuildActionKeys(for:)` | `private` | 12 |
| `MacKeyboardAccessoryBar` | `makeKeyButton(title:width:accessibilityLabel:)` | `private` | 11 |
| `MacKeyboardAccessoryBar` | `syncModifiers(_:)` | `internal` | 11 |
| `MacKeyboardAccessoryBar` | `updateBiometricKeyVisibility(isVisible:)` | `internal` | 4 |
| `MacKeyboardAccessoryBar` | `updateAccessibility(language:)` | `internal` | 4 |

### `ios/JustRemoteiOS/UI/QRScannerView.swift` (13)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `CameraUnavailableReason` | `message(in:)` | `internal` | 22 |
| `QRScannerSheetView (static)` | `initialUnavailableReason()` | `private` | 9 |
| `QRScannerSheetView` | `scannerCircleButton(systemImage:foreground:accessibilityLabel:action:)` | `private` | 15 |
| `QRScannerSheetView` | `setTorch(enabled:)` | `private` | 13 |
| `VisionQRScannerRepresentable` | `makeCoordinator()` | `internal` | 3 |
| `VisionQRScannerRepresentable` | `makeUIViewController(context:)` | `internal` | 16 |
| `VisionQRScannerRepresentable` | `updateUIViewController(_:context:)` | `internal` | 5 |
| `VisionQRScannerRepresentable (static)` | `dismantleUIViewController(_:coordinator:)` | `internal` | 5 |
| `VisionQRScannerRepresentable.Coordinator` | `startScanningIfNeeded(_:)` | `internal` | 8 |
| `VisionQRScannerRepresentable.Coordinator` | `dataScanner(_:didAdd:allItems:)` | `internal` | 7 |
| `VisionQRScannerRepresentable.Coordinator` | `dataScanner(_:didUpdate:allItems:)` | `internal` | 7 |
| `VisionQRScannerRepresentable.Coordinator` | `dataScanner(_:becameUnavailableWithError:)` | `internal` | 13 |
| `VisionQRScannerRepresentable.Coordinator` | `handleItems(_:from:)` | `private` | 13 |

### `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` (130)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `CanvasGeometry (static)` | `aspectFitRect(videoDimensions:in:screenScale:)` | `internal` | 13 |
| `CanvasGeometry` | `normalizedPoint(for:)` | `internal` | 5 |
| `CanvasGeometry` | `viewPoint(forNormalized:)` | `internal` | 3 |
| `CanvasGeometry` | `clampedPan(_:)` | `internal` | 6 |
| `CanvasGeometry` | `visibleViewportRect(screenScale:)` | `internal` | 14 |
| `RemoteCanvasZoomController` | `resetZoom()` | `internal` | 1 |
| `RemoteCanvasZoomController` | `recommendedVirtualDisplayLogicalSize(scaleFactor:)` | `internal` | 3 |
| `RemoteCanvasZoomController (static)` | `recommendedVirtualDisplayLogicalSize(for:screenScale:scaleFactor:)` | `internal` | 14 |
| `RemoteCanvasZoomController (static)` | `preferredMinificationFilter(imagePixelWidth:layerPointWidth:screenScale:)` | `internal` | 6 |
| `RemoteCanvasZoomController (static)` | `snapToPixelGrid(_:screenScale:)` | `internal` | 4 |
| `RemoteCanvasZoomController (static)` | `unzoomedViewportRect(canvasWidth:canvasHeight:screenScale:zoomScale:)` | `internal` | 7 |
| `RemoteCanvasZoomController (static)` | `visibleViewportRect(canvasSize:baseSize:zoomScale:panOffset:screenScale:)` | `internal` | 6 |
| `RemoteCanvasContainer` | `makeUIViewController(context:)` | `internal` | 5 |
| `RemoteCanvasContainer` | `updateUIViewController(_:context:)` | `internal` | 9 |
| `RemoteCanvasContainer` | `applyProps(to:)` | `private` | 8 |
| `RemoteCanvasContainer (static)` | `dismantleUIViewController(_:coordinator:)` | `internal` | 3 |
| `RemoteCanvasViewController` | `loadView()` | `internal` | 1 |
| `RemoteCanvasViewController` | `viewDidLoad()` | `internal` | 5 |
| `RemoteCanvasViewController` | `viewDidAppear(_:)` | `internal` | 11 |
| `RemoteCanvasViewController` | `viewWillDisappear(_:)` | `internal` | 4 |
| `RemoteCanvasViewController` | `tearDownActiveInteractionState()` | `private` | 7 |
| `RemoteCanvasViewController` | `syncPreferences(_:)` | `internal` | 1 |
| `RemoteCanvasViewController` | `syncKeyboardOcclusionHeight(_:)` | `internal` | 1 |
| `RemoteCanvasViewController` | `updateVideoDimensions(_:)` | `internal` | 1 |
| `RemoteCanvasViewController` | `syncImageLayers()` | `internal` | 1 |
| `RemoteCanvasViewController` | `syncPreferredZoomForActiveHost()` | `internal` | 1 |
| `RemoteCanvasViewController` | `syncPictureInPictureState(isConnected:)` | `internal` | 13 |
| `RemoteCanvasViewController` | `attachPiPAudioSessionCallback()` | `private` | 11 |
| `RemoteCanvasViewController` | `stopPictureInPictureIfActive()` | `internal` | 8 |
| `RemoteCanvasViewController` | `startLifecycleObservers()` | `private` | 7 |
| `RemoteCanvasViewController` | `stopLifecycleObservers()` | `private` | 7 |
| `RemoteCanvasViewController` | `handleAppDidBecomeActive()` | `private` | 8 |
| `RemoteCanvasViewController` | `handleSoftwareKeyboardDidHide()` | `private` | 1 |
| `RemoteCanvasViewController` | `restoreHardwareKeyboardFocusIfNeeded()` | `private` | 8 |
| `RemoteCanvasViewController` | `scheduleFocusRetry()` | `private` | 9 |
| `RemoteCanvasViewController` | `startHardwareMousePassthrough()` | `private` | 9 |
| `RemoteCanvasViewController` | `stopHardwareMousePassthrough()` | `private` | 11 |
| `RemoteCanvasViewController` | `handleMouseDidConnect(_:)` | `private` | 4 |
| `RemoteCanvasViewController` | `handleMouseDidBecomeCurrent(_:)` | `private` | 4 |
| `RemoteCanvasViewController` | `handleMouseDidDisconnect(_:)` | `private` | 4 |
| `RemoteCanvasViewController` | `handlePointerLockStateDidChange(_:)` | `private` | 1 |
| `RemoteCanvasViewController` | `updatePointerLockState(isConnected:)` | `private` | 4 |
| `RemoteCanvasViewController` | `syncActualPointerLockState()` | `private` | 4 |
| `RemoteCanvasViewController` | `attachHardwareMouse(_:)` | `private` | 11 |
| `RemoteCanvasViewController` | `detachHandlers(from:)` | `private` | 5 |
| `RemoteCanvasViewController` | `releaseStuckMouseButtons()` | `private` | 6 |
| `RemoteCanvasViewController (static)` | `shouldYieldHardwareMouseMove(isPointerLocked:hasPressedHardwareButtons:hasActiveIndirectPointerTouch:isIndirectHoverRecent:isIndirectPointerTouchRecent:)` | `internal` | 9 |
| `RemoteCanvasViewController (static)` | `shouldYieldHardwareMouseButtonDown(button:isPointerLocked:isIndirectPointerTouchActiveOrRecent:)` | `internal` | 3 |
| `RemoteCanvasViewController (static)` | `isAssistiveTouchPointerPress(hasConnectedHardwareMouse:isPointerLocked:touchType:buttonMaskRawValue:activeTouchCount:touchLocation:touchMajorRadius:lastHoverLocation:)` | `internal` | 11 |
| `RemoteCanvasViewController` | `handleHardwareMouseMove(deltaX:deltaY:)` | `private` | 13 |
| `RemoteCanvasViewController` | `handleHardwareMouseButton(_:pressed:)` | `private` | 15 |
| `RemoteCanvasViewController` | `handleHardwareMouseScroll(xValue:yValue:)` | `private` | 6 |
| `RemoteCanvasViewController` | `configurePictureInPicture()` | `private` | 19 |
| `RemoteCanvasViewController` | `releaseStuckHardwareKeys()` | `private` | 5 |
| `RemoteCanvasViewController` | `pressesBegan(_:with:)` | `internal` | 13 |
| `RemoteCanvasViewController` | `pressesEnded(_:with:)` | `internal` | 11 |
| `RemoteCanvasViewController` | `pressesCancelled(_:with:)` | `internal` | 1 |
| `<top-level>` | `pictureInPictureControllerWillStartPictureInPicture(_:)` | `internal` | 3 |
| `<top-level>` | `pictureInPictureControllerDidStartPictureInPicture(_:)` | `internal` | 7 |
| `<top-level>` | `pictureInPictureControllerDidStopPictureInPicture(_:)` | `internal` | 10 |
| `<top-level>` | `pictureInPictureController(_:failedToStartPictureInPictureWithError:)` | `internal` | 3 |
| `<top-level>` | `pictureInPictureController(_:restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:)` | `internal` | 1 |
| `<top-level>` | `pictureInPictureController(_:setPlaying:)` | `internal` | 1 |
| `<top-level>` | `pictureInPictureControllerTimeRangeForPlayback(_:)` | `internal` | 1 |
| `<top-level>` | `pictureInPictureControllerIsPlaybackPaused(_:)` | `internal` | 1 |
| `<top-level>` | `pictureInPictureController(_:didTransitionToRenderSize:)` | `internal` | 1 |
| `<top-level>` | `pictureInPictureController(_:skipByInterval:completion:)` | `internal` | 1 |
| `DirectVideoEnqueueBridge` | `markInvalid()` | `internal` | 1 |
| `DirectVideoEnqueueBridge` | `enqueueDirect(_:header:onFirstValidKeyframe:onDecodeFailure:)` | `internal` | 13 |
| `MacTouchSurfaceController` | `updateSurfaceSize(_:)` | `internal` | 1 |
| `MacTouchSurfaceController` | `updateCanvasZoomed(_:)` | `internal` | 1 |
| `MacTouchSurfaceController` | `syncPreferences(_:)` | `internal` | 6 |
| `MacTouchSurfaceController` | `syncCursor(_:)` | `internal` | 1 |
| `MacTouchSurfaceController` | `handleTouchesBegan(_:allActiveTouches:)` | `internal` | 7 |
| `MacTouchSurfaceController` | `handleTouchesMoved(_:allActiveTouches:)` | `internal` | 5 |
| `MacTouchSurfaceController` | `handleTouchesEnded(_:allActiveTouches:)` | `internal` | 5 |
| `MacTouchSurfaceController` | `handleTouchesCancelled(_:allActiveTouches:)` | `internal` | 4 |
| `MacTouchSurfaceController` | `cancelInput()` | `internal` | 1 |
| `MacTouchSurfaceController` | `stopDisplayLink()` | `internal` | 1 |
| `MacTouchSurfaceController` | `handleWillResignActive()` | `private` | 1 |
| `MacTouchSurfaceController` | `handleHoldDrag(_:)` | `private` | 3 |
| `MacTouchSurfaceController` | `makeSamples(from:)` | `private` | 4 |
| `MacTouchSurfaceController` | `centroid(of:)` | `private` | 7 |
| `MacTouchSurfaceController` | `dispatch(_:)` | `private` | 13 |
| `MacTouchSurfaceController` | `updateDisplayLink()` | `private` | 9 |
| `MacTouchSurfaceController` | `handleMomentumTick(_:)` | `private` | 5 |
| `RemoteCanvasSurfaceView` | `setupLayers()` | `private` | 18 |
| `RemoteCanvasSurfaceView` | `keepControlTimebaseRunning()` | `private` | 11 |
| `RemoteCanvasSurfaceView` | `cancelInput()` | `internal` | 9 |
| `RemoteCanvasSurfaceView` | `canvasGeometry(scale:pan:)` | `private` | 4 |
| `RemoteCanvasSurfaceView` | `normalizedPoint(for:)` | `private` | 1 |
| `RemoteCanvasSurfaceView` | `handleIndirectHover(_:)` | `private` | 8 |
| `RemoteCanvasSurfaceView` | `handleIndirectScroll(_:)` | `private` | 17 |
| `RemoteCanvasSurfaceView` | `attachClientCallbacks()` | `internal` | 23 |
| `RemoteCanvasSurfaceView` | `detachClientCallbacks()` | `internal` | 9 |
| `RemoteCanvasSurfaceView` | `syncPreferences(_:)` | `internal` | 3 |
| `RemoteCanvasSurfaceView` | `syncDirectTouchCursorVisibility()` | `private` | 5 |
| `RemoteCanvasSurfaceView` | `updateVideoDimensions(_:)` | `internal` | 4 |
| `RemoteCanvasSurfaceView` | `layoutSubviews()` | `internal` | 13 |
| `RemoteCanvasSurfaceView` | `restorePreferredZoomIfNeeded()` | `internal` | 6 |
| `RemoteCanvasSurfaceView` | `contentFrame(for:)` | `private` | 5 |
| `RemoteCanvasSurfaceView` | `handleVideoDecodeFailure(encoding:)` | `private` | 3 |
| `RemoteCanvasSurfaceView` | `flushVideoRenderer()` | `internal` | 3 |
| `RemoteCanvasSurfaceView` | `appendCrispPatch(_:)` | `private` | 19 |
| `RemoteCanvasSurfaceView` | `clearCrispPatches()` | `private` | 4 |
| `RemoteCanvasSurfaceView` | `syncImageLayers()` | `internal` | 22 |
| `RemoteCanvasSurfaceView` | `clearZoomedCrispLayer()` | `private` | 3 |
| `RemoteCanvasSurfaceView` | `updateCrispMinificationFilters()` | `private` | 7 |
| `RemoteCanvasSurfaceView` | `applyCursorShape(_:)` | `private` | 5 |
| `RemoteCanvasSurfaceView` | `updateCursorLayer(_:allowEdgeFollow:)` | `private` | 13 |
| `RemoteCanvasSurfaceView` | `setKeyboardOcclusionHeight(_:)` | `internal` | 22 |
| `RemoteCanvasSurfaceView` | `spawnClickRipple(nx:ny:isRightClick:)` | `private` | 17 |
| `RemoteCanvasSurfaceView` | `fittedBaseRect()` | `private` | 3 |
| `RemoteCanvasSurfaceView` | `layoutContentLayer(animated:)` | `private` | 26 |
| `RemoteCanvasSurfaceView` | `applyPan(dx:dy:)` | `private` | 6 |
| `RemoteCanvasSurfaceView` | `setZoom(scale:pan:animated:persist:)` | `private` | 7 |
| `RemoteCanvasSurfaceView` | `applyPinch(scaleDelta:center:)` | `private` | 9 |
| `RemoteCanvasSurfaceView` | `scheduleZoomPersist()` | `private` | 8 |
| `RemoteCanvasSurfaceView` | `keepCursorVisibleInViewport(normalizedCursor:)` | `private` | 16 |
| `RemoteCanvasSurfaceView` | `currentVisibleViewportRect()` | `private` | 3 |
| `RemoteCanvasSurfaceView` | `scheduleViewportReport(immediate:)` | `private` | 18 |
| `RemoteCanvasSurfaceView` | `isPointerButtonTouch(_:event:isBegan:)` | `private` | 11 |
| `RemoteCanvasSurfaceView` | `partitionTouches(_:event:isBegan:onPointer:onHardwareDragTouch:)` | `private` | 10 |
| `RemoteCanvasSurfaceView` | `touchesBegan(_:with:)` | `internal` | 11 |
| `RemoteCanvasSurfaceView` | `touchesMoved(_:with:)` | `internal` | 12 |
| `RemoteCanvasSurfaceView` | `finishIndirectPointer(_:moveFirst:)` | `private` | 10 |
| `RemoteCanvasSurfaceView` | `touchesEnded(_:with:)` | `internal` | 6 |
| `RemoteCanvasSurfaceView` | `touchesCancelled(_:with:)` | `internal` | 4 |
| `HardwareKeyMapper (static)` | `map(_:)` | `internal` | 9 |
| `HardwareKeyMapper (static)` | `protocolCode(for:)` | `internal` | 11 |

### `ios/JustRemoteiOS/UI/SessionView.swift` (26)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `MacInputFocusPolicy (static)` | `shouldAutoShowKeyboard(focus:context:)` | `internal` | 11 |
| `MacInputFocusPolicy (static)` | `shouldShowSecurePasswordPill(focus:context:)` | `internal` | 6 |
| `SessionView` | `focusPolicyContext(now:)` | `private` | 16 |
| `SessionView (static)` | `composerBottomPadding(keyboardHeight:)` | `internal` | 3 |
| `SessionView (static)` | `shouldAutoRestorePhoneMic(wantsPhoneMicActive:isConnected:isObserveOnly:isMicDriverInstalled:isPhoneMicEnabled:isStreaming:isVoiceDictationListening:)` | `internal` | 12 |
| `SessionView` | `handleAppear()` | `private` | 17 |
| `SessionView` | `handleDisappear()` | `private` | 13 |
| `SessionView` | `handleKeyboardFrameNotification(_:)` | `private` | 9 |
| `SessionView` | `handleCapsuleAction(_:)` | `private` | 45 |
| `SessionView` | `pasteFromIOSClipboard()` | `private` | 21 |
| `SessionView` | `toggleNativeKeyboard()` | `private` | 10 |
| `SessionView` | `dismissActiveInputsForModal(cancelVoice:)` | `private` | 6 |
| `SessionView` | `restorePhoneMicIfNeeded()` | `private` | 9 |
| `SessionView` | `setPhoneMic(enabled:showToast:)` | `private` | 29 |
| `SessionView` | `stopPhoneMic(notifyMac:restoreAudioSession:)` | `private` | 4 |
| `SessionView` | `toggleVoiceDictation()` | `private` | 17 |
| `SessionView` | `commitVoiceDictation(submit:)` | `private` | 21 |
| `SessionView` | `showVoiceReturnPrompt()` | `private` | 8 |
| `SessionView` | `dismissVoiceReturnPrompt()` | `private` | 5 |
| `SessionView` | `sendVoiceReturnAndDismiss()` | `private` | 7 |
| `SessionView` | `showVoiceError(_:)` | `private` | 8 |
| `SessionView` | `macFileOfferBanner(_:)` | `private` | 20 |
| `SessionView` | `privacyOverrideHeader(singleLine:)` | `private` | 8 |
| `SessionView` | `scheduleAdaptiveVirtualDisplaySync(immediate:)` | `private` | 31 |
| `SessionView` | `applyPersistedViewModeIfNeeded()` | `private` | 8 |
| `SessionView` | `applyOptionalVerificationFlags()` | `private` | 5 |

### `macos/Sources/JustRemoteApp/DesignComponents.swift` (3)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `JustDesignTokens (static)` | `snappy(reduceMotion:)` | `internal` | 3 |
| `JustDesignTokens (static)` | `quick(reduceMotion:)` | `internal` | 3 |
| `JustTactilePlainButtonStyle` | `makeBody(configuration:)` | `internal` | 6 |

### `macos/Sources/JustRemoteApp/JustRemoteApp.swift` (10)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `LaunchOptions (static)` | `parse(_:)` | `internal` | 20 |
| `JustRemoteEntryPoint (static)` | `main()` | `internal` | 7 |
| `JustRemoteEntryPoint (static)` | `runMenuBarApp(options:)` | `private` | 8 |
| `JustRemoteEntryPoint (static)` | `runMenuBarSnapshot(outputPath:options:)` | `private` | 57 |
| `JustRemoteEntryPoint (static)` | `runHeadless(options:)` | `private` | 41 |
| `JustRemoteStatusBarController` | `applicationDidFinishLaunching(_:)` | `internal` | 23 |
| `JustRemoteStatusBarController` | `applicationShouldTerminate(_:)` | `internal` | 7 |
| `JustRemoteStatusBarController` | `updateStatusItemAppearance()` | `private` | 31 |
| `JustRemoteStatusBarController` | `togglePopover(_:)` | `private` | 11 |
| `JustRemoteStatusBarController` | `popoverWillShow(_:)` | `internal` | 5 |

### `macos/Sources/JustRemoteApp/L10n.swift` (6)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `AppLanguage` | `t(_:_:)` | `internal` | 3 |
| `AppLanguage` | `menuLabel(in:)` | `internal` | 10 |
| `AppLanguage` | `statusSummary(isRunning:isPaused:clientCount:)` | `internal` | 8 |
| `AppLanguage` | `transportLabel(_:)` | `internal` | 12 |
| `AppLanguage` | `displayName(_:)` | `internal` | 3 |
| `AppLanguage` | `activeTargetLabel(target:displays:windows:)` | `internal` | 21 |

### `macos/Sources/JustRemoteApp/MenuBarView.swift` (4)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `MenuBarView` | `permissionRow(title:granted:action:)` | `private` | 17 |
| `MenuBarView` | `flashFeedback(_:duration:)` | `private` | 7 |
| `MenuBarView` | `copyPairingLink()` | `private` | 6 |
| `MenuBarView` | `updateLaunchAtLogin(enabled:)` | `private` | 10 |

### `macos/Sources/JustRemoteApp/QRCodeGenerator.swift` (1)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `QRCodeGenerator (static)` | `makeCGImage(from:correctionLevel:targetPixels:)` | `internal` | 35 |

### `macos/Sources/JustRemoteApp/UpdaterController.swift` (1)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `UpdaterController` | `checkForUpdates()` | `internal` | 10 |

### `macos/Sources/JustRemoteCore/AppSwitcher.swift` (9)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `AppSwitcher` | `changed(_:)` | `private` | 9 |
| `AppSwitcher` | `remember(_:)` | `private` | 4 |
| `AppSwitcher` | `list(knownIcons:)` | `internal` | 51 |
| `AppSwitcher` | `activate(_:onLaunched:)` | `internal` | 45 |
| `AppSwitcher (static)` | `unminimizeFirstWindowIfNoneVisible(pid:)` | `private` | 20 |
| `AppSwitcher` | `stableDockID(for:standardizedPath:)` | `private` | 11 |
| `AppSwitcher (static)` | `readDockPinnedAppURLs()` | `private` | 19 |
| `AppSwitcher (static)` | `displayName(forAppAt:)` | `private` | 7 |
| `AppSwitcher (static)` | `png(_:)` | `private` | 11 |

### `macos/Sources/JustRemoteCore/AudioEncoder.swift` (58)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `AudioEncoder` | `reset()` | `public` | 6 |
| `AudioEncoder` | `encode(sampleBuffer:)` | `public` | 42 |
| `AudioEncoder` | `encodeInterleavedFloat32(_:)` | `public` | 16 |
| `AudioEncoder (static)` | `packAudioFrame(adtsData:frameId:sampleRate:channels:timestampMs:)` | `public` | 11 |
| `AudioEncoder (static)` | `makeADTSHeader(rawAACLength:sampleRateIndex:channelConfig:)` | `public` | 12 |
| `AudioEncoder` | `setupConverterLocked()` | `private` | 20 |
| `AudioEncoder` | `encodeSingleAACFrameLocked(_:)` | `private` | 26 |
| `CoreAudioProperty (static)` | `get(objectID:selector:scope:element:)` | `internal` | 11 |
| `CoreAudioProperty (static)` | `isSettable(objectID:selector:scope:element:)` | `internal` | 8 |
| `CoreAudioProperty (static)` | `set(objectID:selector:scope:element:value:requireSettableCheck:)` | `internal` | 13 |
| `CoreAudioProperty (static)` | `defaultDeviceID(selector:)` | `internal` | 5 |
| `CoreAudioProperty (static)` | `allDeviceIDs()` | `internal` | 12 |
| `CoreAudioProperty (static)` | `hasChannels(deviceID:scope:)` | `internal` | 11 |
| `CoreAudioProperty (static)` | `transportLabel(for:)` | `internal` | 14 |
| `CoreAudioProperty (static)` | `copyDeviceUID(for:)` | `internal` | 8 |
| `CoreAudioProperty (static)` | `translateUIDToDeviceID(_:)` | `internal` | 12 |
| `<top-level>` | `defaultOutputDeviceID()` | `internal` | 1 |
| `<top-level>` | `defaultSystemOutputDeviceID()` | `internal` | 1 |
| `<top-level>` | `setDefaultOutputDevice(id:)` | `internal` | 1 |
| `<top-level>` | `setDefaultSystemOutputDevice(id:)` | `internal` | 1 |
| `<top-level>` | `outputDevices()` | `internal` | 1 |
| `<top-level>` | `deviceUID(for:)` | `internal` | 1 |
| `<top-level>` | `deviceID(forUID:)` | `internal` | 1 |
| `<top-level>` | `transportLabel(for:)` | `internal` | 1 |
| `<top-level>` | `isMuteSettable(deviceID:element:)` | `internal` | 1 |
| `<top-level>` | `getMute(deviceID:element:)` | `internal` | 1 |
| `<top-level>` | `setMute(deviceID:element:value:)` | `internal` | 1 |
| `<top-level>` | `isVolumeSettable(deviceID:element:)` | `internal` | 1 |
| `<top-level>` | `getVolume(deviceID:element:)` | `internal` | 1 |
| `<top-level>` | `setVolume(deviceID:element:value:)` | `internal` | 1 |
| `<top-level>` | `startObservingDefaultOutputChanges(_:)` | `internal` | 1 |
| `<top-level>` | `startObservingDefaultOutputChanges(_:)` | `internal` | 1 |
| `CoreAudioOutputBackend` | `defaultOutputDeviceID()` | `public` | 3 |
| `CoreAudioOutputBackend` | `defaultSystemOutputDeviceID()` | `public` | 3 |
| `CoreAudioOutputBackend` | `setDefaultOutputDevice(id:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `setDefaultSystemOutputDevice(id:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `outputDevices()` | `public` | 12 |
| `CoreAudioOutputBackend` | `deviceUID(for:)` | `public` | 1 |
| `CoreAudioOutputBackend` | `deviceID(forUID:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `transportLabel(for:)` | `public` | 1 |
| `CoreAudioOutputBackend` | `isMuteSettable(deviceID:element:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `getMute(deviceID:element:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `setMute(deviceID:element:value:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `isVolumeSettable(deviceID:element:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `getVolume(deviceID:element:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `setVolume(deviceID:element:value:)` | `public` | 4 |
| `CoreAudioOutputBackend` | `startObservingDefaultOutputChanges(_:)` | `public` | 20 |
| `MacAudioMuter (static)` | `emergencyRestoreAllMutedDevices()` | `public` | 6 |
| `MacAudioMuter` | `muteIfNeeded()` | `public` | 5 |
| `MacAudioMuter` | `restoreIfNeeded()` | `public` | 5 |
| `MacAudioMuter` | `muteIfNeededLocked()` | `private` | 49 |
| `MacAudioMuter` | `restoreIfNeededLocked()` | `private` | 13 |
| `MacAudioMuter` | `handleExternalDefaultOutputChange()` | `private` | 49 |
| `MacAudioMuter` | `installRecord(_:)` | `private` | 17 |
| `MacAudioMuter` | `updateRecordKeepingObserver(_:)` | `private` | 4 |
| `MacAudioMuter (static)` | `applySilentControl(deviceID:backend:)` | `private` | 22 |
| `MacAudioMuter (static)` | `restoreRecord(_:backend:)` | `private` | 15 |
| `MacAudioMuter (static)` | `restoreControl(deviceID:control:backend:)` | `private` | 8 |

### `macos/Sources/JustRemoteCore/AuthStore.swift` (13)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `AuthStore (static)` | `ephemeral(token:)` | `public` | 3 |
| `AuthStore (static)` | `defaultStorageURL()` | `public` | 7 |
| `AuthStore` | `setOverrideToken(_:)` | `public` | 6 |
| `AuthStore` | `validate(token:)` | `public` | 5 |
| `AuthStore` | `regenerate()` | `public` | 12 |
| `AuthStore` | `pairingURL(mode:port:lanIP:tailscaleAddress:bonjourOrigin:macAddress:hostName:)` | `public` | 45 |
| `AuthStore (static)` | `generateSecureToken(byteCount:)` | `public` | 10 |
| `AuthStore (static)` | `constantTimeEquals(_:_:)` | `public` | 3 |
| `AuthStore (static)` | `loadToken(from:)` | `private` | 8 |
| `AuthStore (static)` | `saveToken(_:to:)` | `private` | 9 |
| `AuthRateLimiter` | `isBlocked(ip:now:)` | `public` | 9 |
| `AuthRateLimiter` | `recordFailure(ip:now:)` | `public` | 20 |
| `AuthRateLimiter` | `reset(ip:)` | `public` | 4 |

### `macos/Sources/JustRemoteCore/CaptureManager.swift` (27)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `ScreenCaptureKitProvider` | `latestFrame()` | `public` | 1 |
| `ScreenCaptureKitProvider` | `noteUserInput()` | `public` | 4 |
| `ScreenCaptureKitProvider (static)` | `shouldSkipDuplicateFrame(hasPreviousFrame:rawDirtyRectsCount:sameSize:contentHash:lastContentHash:isInputBypassActive:)` | `public` | 8 |
| `ScreenCaptureKitProvider (static)` | `isOwnPrivacyCurtainWindow(ownerPID:windowLayer:title:currentPID:)` | `public` | 8 |
| `ScreenCaptureKitProvider (static)` | `computeWindowCaptureRegion(windowFrame:displayBounds:displayScale:)` | `public` | 12 |
| `ScreenCaptureKitProvider (static)` | `bestMatchingDisplay(for:displays:)` | `public` | 10 |
| `ScreenCaptureKitProvider` | `refreshTargets()` | `public` | 17 |
| `ScreenCaptureKitProvider` | `start(target:)` | `public` | 9 |
| `ScreenCaptureKitProvider` | `selectTarget(_:)` | `public` | 12 |
| `ScreenCaptureKitProvider` | `stop()` | `public` | 4 |
| `ScreenCaptureKitProvider` | `setShowsCursor(_:)` | `public` | 8 |
| `ScreenCaptureKitProvider` | `setAudioEnabled(_:)` | `public` | 8 |
| `ScreenCaptureKitProvider` | `setExcludedWindowIDs(_:)` | `public` | 13 |
| `ScreenCaptureKitProvider` | `syncLiveBounds(for:)` | `public` | 41 |
| `ScreenCaptureKitProvider` | `focusWindowIfNeeded(for:)` | `public` | 3 |
| `ScreenCaptureKitProvider` | `focusWindowIfNeeded(for:windows:)` | `private` | 9 |
| `ScreenCaptureKitProvider` | `fetchShareableCatalog(expectedGen:)` | `private` | 8 |
| `ScreenCaptureKitProvider` | `updateStreamConfig(_:)` | `private` | 9 |
| `ScreenCaptureKitProvider` | `stopCurrentStream()` | `private` | 9 |
| `ScreenCaptureKitProvider` | `shouldExcludeWindow(_:explicitIDs:)` | `private` | 5 |
| `ScreenCaptureKitProvider (static)` | `makeStreamConfiguration(_:)` | `private` | 19 |
| `ScreenCaptureKitProvider` | `configureAndStartStream(content:displays:windows:target:expectedGeneration:)` | `private` | 71 |
| `ScreenCaptureKitProvider` | `buildCatalog(from:screenNames:)` | `private` | 31 |
| `ScreenCaptureKitProvider (static)` | `targetExists(_:displays:windows:)` | `private` | 3 |
| `ScreenCaptureKitProvider (static)` | `logicalBounds(for:displays:windows:)` | `private` | 6 |
| `<top-level>` | `stream(_:didOutputSampleBuffer:of:)` | `public` | 94 |
| `<top-level>` | `stream(_:didStopWithError:)` | `public` | 8 |

### `macos/Sources/JustRemoteCore/DiagnosticLog.swift` (19)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `DiagnosticLog (static)` | `sanitize(_:maxLength:)` | `public` | 12 |
| `<top-level>` | `recordMilestone(_:_:)` | `public` | 3 |
| `<top-level>` | `record(_:_:pinned:)` | `public` | 47 |
| `<top-level>` | `clear()` | `public` | 7 |
| `<top-level> (static)` | `formatTime(_:calendar:)` | `private` | 8 |
| `<top-level>` | `formattedEntries()` | `public` | 14 |
| `<top-level>` | `formattedSnapshot(summary:)` | `public` | 22 |
| `DiagnosticRecordStore (static)` | `defaultStore(maxRecords:)` | `public` | 8 |
| `DiagnosticRecordStore (static)` | `makeSessionID(now:)` | `public` | 9 |
| `DiagnosticRecordStore (static)` | `parseDate(fromSessionID:)` | `private` | 10 |
| `DiagnosticRecordStore (static)` | `sanitizedFilenameID(_:)` | `private` | 3 |
| `DiagnosticRecordStore (static)` | `extractSubtitle(from:)` | `private` | 14 |
| `DiagnosticRecordStore` | `ensureDirectoryExists()` | `private` | 15 |
| `DiagnosticRecordStore` | `save(sessionID:content:)` | `public` | 12 |
| `DiagnosticRecordStore` | `listRecords()` | `public` | 22 |
| `DiagnosticRecordStore` | `readContent(for:)` | `public` | 3 |
| `DiagnosticRecordStore` | `delete(id:)` | `public` | 5 |
| `DiagnosticRecordStore` | `deleteAll()` | `public` | 13 |
| `DiagnosticRecordStore` | `pruneExcessRecords()` | `private` | 17 |

### `macos/Sources/JustRemoteCore/E2EESession.swift` (12)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `E2EESession.ServerHandshake` | `complete(response:pairingToken:)` | `public` | 37 |
| `E2EESession.ClientHandshakeResult` | `verifyServerOk(_:)` | `public` | 8 |
| `E2EESession (static)` | `beginClientHandshake(challenge:pairingToken:)` | `public` | 45 |
| `E2EESession` | `verifyServerProof(_:)` | `public` | 8 |
| `E2EESession` | `send(opcode:plaintext:submit:)` | `public` | 5 |
| `E2EESession` | `seal(opcode:plaintext:)` | `public` | 25 |
| `E2EESession` | `open(envelope:)` | `public` | 43 |
| `E2EESession (static)` | `deriveKeys(sharedSecret:pairingToken:serverNonce:clientNonce:serverPubRaw:clientPubRaw:)` | `private` | 35 |
| `E2EESession` | `makeNonce(prefix:seq:)` | `private` | 8 |
| `E2EESession` | `readUInt64BE(_:offset:)` | `private` | 8 |
| `E2EESession (static)` | `randomBytes(count:)` | `public` | 6 |
| `E2EESession (static)` | `constantTimeEqual(_:_:)` | `public` | 8 |

### `macos/Sources/JustRemoteCore/FileDropReceiver.swift` (9)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `FileDropReceiver.ActiveTransfer` | `closeAndRemoveTemp()` | `internal` | 5 |
| `FileDropReceiver (static)` | `defaultDownloadsDirectory()` | `public` | 4 |
| `FileDropReceiver (static)` | `sanitizeFileName(_:)` | `public` | 26 |
| `FileDropReceiver (static)` | `uniqueDestinationURL(in:sanitizedName:)` | `public` | 22 |
| `FileDropReceiver` | `start(sessionID:id:fileName:totalBytes:)` | `public` | 52 |
| `FileDropReceiver` | `appendChunk(sessionID:id:index:dataBase64:)` | `public` | 30 |
| `FileDropReceiver` | `finish(sessionID:id:revealInFinder:expectedSHA256:)` | `public` | 54 |
| `FileDropReceiver` | `cancelTransfers(for:)` | `public` | 9 |
| `FileDropReceiver` | `cancelAll()` | `public` | 10 |

### `macos/Sources/JustRemoteCore/FrameCodec.swift` (26)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `FrameCodec (static)` | `pack(header:payload:)` | `public` | 19 |
| `FrameCodec (static)` | `unpack(_:)` | `public` | 18 |
| `FrameCodec (static)` | `computeTilePixelRect(viewport:displayW:displayH:)` | `public` | 8 |
| `FrameCodec (static)` | `appendBigEndian(_:to:)` | `private` | 4 |
| `FrameCodec (static)` | `readBE(_:offset:)` | `private` | 7 |
| `FrameContentHasher (static)` | `hash(pixelBuffer:)` | `public` | 10 |
| `FrameContentHasher (static)` | `hash(cgImage:)` | `public` | 7 |
| `FrameContentHasher (static)` | `sampleGridHash(base:width:height:bytesPerRow:bytesPerPixel:)` | `private` | 21 |
| `FrameContentHasher (static)` | `mix(_:_:)` | `private` | 1 |
| `ImageIOFrameEncoder` | `encodeViewportCrisp(frame:frameId:viewport:maxLongEdge:minLongEdge:pngByteBudget:jpegFallbackQuality:forced:preferQOILZFSE:)` | `public` | 74 |
| `ImageIOFrameEncoder (static)` | `clipDirtyRectsToViewport(_:viewport:displayW:displayH:)` | `public` | 6 |
| `ImageIOFrameEncoder (static)` | `unionMicroDirtyRect(_:displayW:displayH:maxAreaRatio:padding:)` | `public` | 14 |
| `ImageIOFrameEncoder` | `encodeLosslessDirtyRectPatch(frame:frameId:dirtyRect:maxBytes:preferQOILZFSE:)` | `public` | 25 |
| `ImageIOFrameEncoder (static)` | `packVideoFrame(unit:frameId:displayW:displayH:timestampMs:)` | `public` | 7 |
| `ImageIOFrameEncoder (static)` | `encodeJPEG(_:quality:)` | `public` | 3 |
| `ImageIOFrameEncoder (static)` | `encodePNG(_:fastFilter:)` | `public` | 4 |
| `ImageIOFrameEncoder (static)` | `resize(_:toWidth:height:)` | `public` | 8 |
| `ImageIOFrameEncoder (static)` | `canonicalDimensions(for:)` | `private` | 6 |
| `ImageIOFrameEncoder (static)` | `encodeDirectBGRA32QOI(frame:canonicalW:canonicalH:x:y:w:h:)` | `private` | 6 |
| `ImageIOFrameEncoder (static)` | `packTileFrame(_:_:_:_:_:_:_:_:_:_:_:_:)` | `private` | 16 |
| `ImageIOFrameEncoder (static)` | `encodeImageIO(_:type:options:)` | `private` | 6 |
| `ImageIOFrameEncoder (static)` | `cropBGRA32PixelBuffer(_:rect:)` | `private` | 18 |
| `ImageIOFrameEncoder (static)` | `cropFrameRegion(_:canonicalRect:canonicalW:canonicalH:minDimension:)` | `private` | 11 |
| `QOICodec (static)` | `encodePixelBufferBGRA32ToQOILZFSE(_:cropX:cropY:cropW:cropH:)` | `public` | 12 |
| `QOICodec (static)` | `encodeCGImageToQOILZFSE(_:)` | `public` | 18 |
| `QOICodec (static)` | `encodeBGRA32ToQOILZFSE(base:bytesPerRow:cropX:cropY:width:height:)` | `public` | 71 |

### `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` (15)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `HardwareVideoEncoder (static)` | `minLegibleBitrateBps(width:height:)` | `public` | 3 |
| `HardwareVideoEncoder (static)` | `dataRateLimitBytesPerSecond(forBitrateBps:width:height:)` | `public` | 5 |
| `HardwareVideoEncoder (static)` | `probeHardwareHEVCProfile(_:)` | `private` | 25 |
| `HardwareVideoEncoder (static)` | `queryUsingHardwareEncoder(_:)` | `private` | 9 |
| `HardwareVideoEncoder` | `requestKeyframe()` | `public` | 1 |
| `HardwareVideoEncoder` | `reset()` | `public` | 1 |
| `HardwareVideoEncoder` | `resetAsync()` | `public` | 4 |
| `HardwareVideoEncoder` | `encode(pixelBuffer:preferredCodec:maxLongEdge:bitrateBps:quality:forceKeyframe:paced:)` | `public` | 61 |
| `HardwareVideoEncoder` | `configureSessionLocked(geometry:rate:)` | `private` | 46 |
| `HardwareVideoEncoder` | `applyRatePropertiesLocked(_:width:height:rate:)` | `private` | 7 |
| `HardwareVideoEncoder` | `invalidateSessionLocked()` | `private` | 5 |
| `HardwareVideoEncoder` | `prepareFullRangeSRGBPixelBufferLocked(_:width:height:pixelFormat:)` | `private` | 29 |
| `HardwareVideoEncoder (static)` | `alignedTargetSize(srcW:srcH:maxLongEdge:)` | `private` | 9 |
| `HardwareVideoEncoder (static)` | `convertSampleBufferToAnnexB(_:codec:)` | `private` | 72 |
| `HardwareVideoEncoder` | `parseAndBuild(_:)` | `internal` | 31 |

### `macos/Sources/JustRemoteCore/HostNotice.swift` (2)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `HostNotice (static)` | `localized(_:isChinese:)` | `public` | 15 |
| `HostNotice (static)` | `displayName(_:isChinese:)` | `public` | 15 |

### `macos/Sources/JustRemoteCore/InputFocusProbe.swift` (20)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `InputFocusDeduplicator` | `reset()` | `public` | 1 |
| `InputFocusDeduplicator` | `shouldEmit(_:trigger:)` | `public` | 14 |
| `InputFocusProbe (static)` | `classifyAXElement(_:)` | `private` | 15 |
| `InputFocusProbe (static)` | `frameContainsClick(_:_:)` | `private` | 3 |
| `InputFocusProbe (static)` | `canClimbFromHitLeaf(_:)` | `public` | 3 |
| `InputFocusProbe (static)` | `shouldCacheManualAXStatus(_:)` | `public` | 3 |
| `InputFocusProbe (static)` | `evaluate(element:environment:trigger:clickPoint:elementAtClickPoint:hitMatchesFocused:)` | `public` | 47 |
| `InputFocusProbe (static)` | `validateClickContainment(focused:clickPoint:hit:hitMatchesFocused:)` | `private` | 23 |
| `InputFocusProbe` | `reset()` | `public` | 3 |
| `InputFocusProbe` | `scheduleClickProbe(delayMs:retryDelayMs:clickPoint:shouldContinue:onEmit:)` | `public` | 10 |
| `InputFocusProbe` | `runClickAttempt(gen:delayMs:isRetry:retryDelayMs:clickPoint:shouldContinue:onEmit:)` | `private` | 18 |
| `InputFocusProbe` | `runPollProbe(shouldContinue:onEmit:)` | `public` | 10 |
| `InputFocusProbe` | `probeSync(trigger:clickPoint:)` | `private` | 28 |
| `InputFocusProbe` | `enableManualAccessibilityIfNeeded()` | `private` | 16 |
| `InputFocusProbe` | `readFocusedAXElement()` | `private` | 9 |
| `InputFocusProbe` | `readEditableElementAtPosition(_:focused:)` | `private` | 26 |
| `InputFocusProbe` | `readAXElementSnapshot(_:)` | `private` | 26 |
| `InputFocusProbe` | `readSecureInputEnvironment()` | `private` | 11 |
| `InputFocusProbe` | `readTopmostVisibleWindowBundleID()` | `private` | 14 |
| `InputFocusProbe` | `readConsoleSecureInputPIDs()` | `private` | 8 |

### `macos/Sources/JustRemoteCore/InputInjector.swift` (46)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `KeyModifiers (static)` | `from(names:)` | `public` | 13 |
| `SystemCursorDetector (static)` | `currentShape()` | `public` | 7 |
| `SleepPreventer` | `activate()` | `public` | 11 |
| `SleepPreventer` | `deactivate()` | `public` | 8 |
| `SleepPreventer (static)` | `wakeDisplay()` | `public` | 4 |
| `KeyCodeMapper (static)` | `virtualKeyCode(for:)` | `public` | 3 |
| `KeyCodeMapper (static)` | `asciiKeyChord(for:)` | `public` | 4 |
| `InputInjector.State` | `resolvePoint(nx:ny:dx:dy:)` | `internal` | 6 |
| `InputInjector.State` | `nextClickStreak(button:point:explicitCount:)` | `internal` | 15 |
| `InputInjector` | `updateTargetBounds(_:)` | `public` | 4 |
| `InputInjector` | `readMockClipboardImage()` | `public` | 1 |
| `InputInjector` | `clearRecordedActions()` | `public` | 1 |
| `InputInjector (static)` | `mapNormalizedToGlobal(nx:ny:bounds:)` | `public` | 6 |
| `InputInjector` | `moveMouse(nx:ny:dx:dy:)` | `public` | 10 |
| `InputInjector` | `mouseDown(button:nx:ny:)` | `public` | 11 |
| `InputInjector` | `mouseUp(button:nx:ny:)` | `public` | 11 |
| `InputInjector` | `click(button:nx:ny:clickCount:)` | `public` | 15 |
| `InputInjector (static)` | `accumulateScrollStep(delta:remainder:)` | `public` | 6 |
| `InputInjector` | `scroll(dx:dy:nx:ny:phase:momentumPhase:)` | `public` | 22 |
| `InputInjector (static)` | `heldStandaloneModifiers(from:)` | `public` | 5 |
| `InputInjector (static)` | `modifierKeyCodes(for:)` | `private` | 3 |
| `InputInjector` | `keyDown(code:modifiers:)` | `public` | 1 |
| `InputInjector` | `keyUp(code:modifiers:)` | `public` | 1 |
| `InputInjector` | `postKey(code:down:modifiers:)` | `private` | 13 |
| `InputInjector` | `keyCombo(code:modifiers:)` | `public` | 10 |
| `InputInjector` | `releaseAllInputs()` | `public` | 21 |
| `InputInjector (static)` | `splitIntoUnicodeTokens(_:maxUTF16Units:)` | `public` | 19 |
| `InputInjector` | `flush()` | `internal` | 1 |
| `InputInjector` | `appendUnits(_:)` | `internal` | 4 |
| `<top-level>` | `injectPrompt(text:submit:deleteCount:onComplete:)` | `public` | 36 |
| `<top-level>` | `typePassword(_:submit:)` | `public` | 15 |
| `<top-level>` | `writeClipboard(_:paste:)` | `public` | 9 |
| `<top-level>` | `writeClipboardImage(_:paste:)` | `public` | 8 |
| `<top-level>` | `writePasteboard(paste:write:)` | `private` | 12 |
| `<top-level>` | `isInternalClipboardChangeCount(_:)` | `public` | 3 |
| `<top-level>` | `recordInternalClipboardChangeCount(_:)` | `private` | 7 |
| `<top-level>` | `recordIfDryRun(_:)` | `private` | 5 |
| `<top-level>` | `postKeyTap(keyCode:modifiers:unicodeChar:)` | `private` | 4 |
| `<top-level>` | `postMouseEvent(type:point:button:clickCount:)` | `private` | 8 |
| `<top-level> (static)` | `standaloneModifierFlag(for:)` | `public` | 4 |
| `<top-level> (static)` | `isStandaloneModifierKeyCode(_:)` | `public` | 3 |
| `<top-level> (static)` | `standaloneModifierFlags(forKeyCode:keyDown:otherModifiers:pressedKeyCodes:)` | `public` | 11 |
| `<top-level> (static)` | `effectiveCGEventFlags(forKeyCode:modifiers:)` | `public` | 5 |
| `<top-level> (static)` | `makeKeyEvent(keyCode:keyDown:modifiers:pressedKeyCodes:unicodeChar:)` | `public` | 15 |
| `<top-level>` | `postKeyEvent(keyCode:keyDown:modifiers:pressedKeyCodes:unicodeChar:)` | `private` | 3 |
| `<top-level>` | `postUnicodeChunk(_:)` | `private` | 15 |

### `macos/Sources/JustRemoteCore/MacOSWindowingHelpers.swift` (12)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `MacOSWindowing (static)` | `displayID(for:)` | `public` | 6 |
| `MacOSWindowing (static)` | `matchedNSScreen(for:)` | `public` | 7 |
| `MacOSWindowing (static)` | `screenLocalizedNamesByDisplayID()` | `public` | 9 |
| `MacOSWindowing (static)` | `displayMetrics(for:fallbackPixelWidth:fallbackPixelHeight:)` | `public` | 14 |
| `MacOSWindowing (static)` | `parseWindowBounds(_:)` | `public` | 11 |
| `MacOSWindowing (static)` | `queryWindowBounds(windowID:)` | `public` | 7 |
| `MacOSWindowing (static)` | `onScreenWindowList()` | `public` | 3 |
| `MacOSWindowing (static)` | `windowID(for:)` | `public` | 6 |
| `MacOSWindowing (static)` | `copyAXWindows(for:)` | `public` | 9 |
| `MacOSWindowing (static)` | `copyAXString(_:_:)` | `public` | 5 |
| `MacOSWindowing (static)` | `copyAXBool(_:_:)` | `public` | 5 |
| `MacOSWindowing (static)` | `readAXFrame(_:)` | `public` | 20 |

### `macos/Sources/JustRemoteCore/MockCaptureProvider.swift` (26)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `MockCaptureProvider` | `latestFrame()` | `public` | 1 |
| `MockCaptureProvider` | `syncLiveBounds(for:)` | `public` | 3 |
| `MockCaptureProvider` | `setMockVirtualDisplay(enabled:logicalWidth:logicalHeight:)` | `public` | 21 |
| `MockCaptureProvider` | `setShowsCursor(_:)` | `public` | 8 |
| `MockCaptureProvider` | `setAudioEnabled(_:)` | `public` | 1 |
| `MockCaptureProvider` | `setExcludedWindowIDs(_:)` | `public` | 1 |
| `MockCaptureProvider` | `focusWindowIfNeeded(for:)` | `public` | 1 |
| `MockCaptureProvider` | `mockCursorShape(at:ny:)` | `public` | 5 |
| `MockCaptureProvider` | `simulateStreamInterruption()` | `public` | 8 |
| `MockCaptureProvider` | `updateMockCursor(nx:ny:)` | `public` | 7 |
| `MockCaptureProvider` | `recordMockPrompt(_:)` | `public` | 10 |
| `MockCaptureProvider` | `refreshTargets()` | `public` | 4 |
| `MockCaptureProvider` | `start(target:)` | `public` | 11 |
| `MockCaptureProvider` | `selectTarget(_:)` | `public` | 7 |
| `MockCaptureProvider` | `stop()` | `public` | 4 |
| `MockCaptureProvider` | `runOnRenderQueue(_:)` | `private` | 5 |
| `MockCaptureProvider` | `makeCatalog(target:virtualDisplay:)` | `private` | 8 |
| `MockCaptureProvider` | `startTimerOnRenderQueue()` | `private` | 9 |
| `MockCaptureProvider` | `stopTimerOnRenderQueue()` | `private` | 3 |
| `MockCaptureProvider` | `emitSingleFrameOnRenderQueue(forceFullDirty:)` | `private` | 36 |
| `MockCaptureProvider (static)` | `displays(with:)` | `private` | 1 |
| `MockCaptureProvider (static)` | `targetExists(_:displays:)` | `private` | 3 |
| `MockCaptureProvider (static)` | `logicalBounds(for:virtualDisplay:)` | `private` | 6 |
| `MockCaptureProvider (static)` | `nativeResolution(for:virtualDisplay:)` | `private` | 6 |
| `MockCaptureProvider (static)` | `renderSyntheticScene(target:width:height:tick:cursorNorm:drawCursor:prompts:)` | `private` | 49 |
| `MockCaptureProvider (static)` | `drawText(_:in:at:size:color:)` | `private` | 15 |

### `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` (16)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `NetworkDiscovery (static)` | `discover(port:includeTailscaleCLI:)` | `public` | 14 |
| `NetworkDiscovery (static)` | `resolveInterfaceMACAddress(interfaceName:)` | `public` | 19 |
| `NetworkDiscovery (static)` | `resolveBonjourHostName()` | `public` | 7 |
| `NetworkDiscovery (static)` | `enumerateIPv4Interfaces()` | `public` | 19 |
| `NetworkDiscovery (static)` | `selectAddresses(from:)` | `public` | 15 |
| `NetworkDiscovery (static)` | `resolveWireTransport(for:hint:)` | `public` | 7 |
| `NetworkDiscovery (static)` | `classifyClientAddress(_:)` | `public` | 10 |
| `NetworkDiscovery (static)` | `extractRemoteIP(from:)` | `public` | 9 |
| `NetworkDiscovery (static)` | `normalizeIPAddress(_:)` | `public` | 7 |
| `NetworkDiscovery (static)` | `parseIPv4(_:)` | `public` | 10 |
| `NetworkDiscovery (static)` | `isLoopback(_:)` | `public` | 1 |
| `NetworkDiscovery (static)` | `isLinkLocal(_:)` | `public` | 1 |
| `NetworkDiscovery (static)` | `isTailscaleCGNAT(_:)` | `public` | 1 |
| `NetworkDiscovery (static)` | `isRFC1918Private(_:)` | `public` | 3 |
| `NetworkDiscovery (static)` | `fetchTailscaleStatus(timeoutSeconds:)` | `public` | 28 |
| `NetworkDiscovery (static)` | `parseTailscaleStatusJSON(_:)` | `public` | 31 |

### `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` (16)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `PrivacyInputFilter` | `reset()` | `public` | 1 |
| `PrivacyInputFilter` | `evaluate(eventType:userData:keyCode:flags:sourceUnixPID:now:)` | `public` | 20 |
| `PrivacyCurtainController.EventTapBox` | `install(tap:source:)` | `internal` | 1 |
| `PrivacyCurtainController.EventTapBox` | `reEnable()` | `internal` | 1 |
| `PrivacyCurtainController.EventTapBox` | `teardown()` | `internal` | 8 |
| `PrivacyCurtainController.CurtainWindowBox` | `closeAll()` | `internal` | 6 |
| `PrivacyCurtainController` | `enable()` | `public` | 17 |
| `PrivacyCurtainController` | `refreshCurtainsForScreenChange()` | `public` | 7 |
| `PrivacyCurtainController` | `simulateLocalEmergencyUnlock()` | `public` | 5 |
| `PrivacyCurtainController` | `disable()` | `public` | 9 |
| `PrivacyCurtainController (static)` | `resolvedIsChinese(storedLanguage:preferredLanguages:)` | `public` | 6 |
| `PrivacyCurtainController (static)` | `makeCurtainWindow(frame:isChinese:)` | `public` | 15 |
| `PrivacyCurtainController (static)` | `reconcileCurtainWindows(existing:targetFrames:isChinese:)` | `public` | 14 |
| `PrivacyCurtainController` | `rebuildCurtainWindows()` | `private` | 20 |
| `PrivacyCurtainController` | `installEventTapIfPermitted()` | `private` | 17 |
| `PrivacyCurtainContentView` | `draw(_:)` | `internal` | 1 |

### `macos/Sources/JustRemoteCore/ProtocolModels.swift` (32)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `ViewportRect` | `clamped()` | `public` | 4 |
| `<top-level>` | `refreshTargets()` | `internal` | 1 |
| `<top-level>` | `start(target:)` | `internal` | 1 |
| `<top-level>` | `selectTarget(_:)` | `internal` | 1 |
| `<top-level>` | `stop()` | `internal` | 1 |
| `<top-level>` | `latestFrame()` | `internal` | 1 |
| `<top-level>` | `syncLiveBounds(for:)` | `internal` | 1 |
| `<top-level>` | `focusWindowIfNeeded(for:)` | `internal` | 1 |
| `<top-level>` | `setShowsCursor(_:)` | `internal` | 1 |
| `<top-level>` | `setAudioEnabled(_:)` | `internal` | 1 |
| `<top-level>` | `setExcludedWindowIDs(_:)` | `internal` | 1 |
| `<top-level>` | `noteUserInput()` | `internal` | 1 |
| `<top-level>` | `noteUserInput()` | `internal` | 1 |
| `<top-level>` | `encodeViewportCrisp(frame:frameId:viewport:maxLongEdge:minLongEdge:pngByteBudget:jpegFallbackQuality:forced:preferQOILZFSE:)` | `internal` | 1 |
| `<top-level>` | `encodeLosslessDirtyRectPatch(frame:frameId:dirtyRect:maxBytes:preferQOILZFSE:)` | `internal` | 1 |
| `<top-level>` | `updateTargetBounds(_:)` | `internal` | 1 |
| `<top-level>` | `moveMouse(nx:ny:dx:dy:)` | `internal` | 1 |
| `<top-level>` | `mouseDown(button:nx:ny:)` | `internal` | 1 |
| `<top-level>` | `mouseUp(button:nx:ny:)` | `internal` | 1 |
| `<top-level>` | `click(button:nx:ny:clickCount:)` | `internal` | 1 |
| `<top-level>` | `scroll(dx:dy:nx:ny:phase:momentumPhase:)` | `internal` | 1 |
| `<top-level>` | `keyDown(code:modifiers:)` | `internal` | 1 |
| `<top-level>` | `keyUp(code:modifiers:)` | `internal` | 1 |
| `<top-level>` | `keyCombo(code:modifiers:)` | `internal` | 1 |
| `<top-level>` | `injectPrompt(text:submit:deleteCount:onComplete:)` | `internal` | 1 |
| `<top-level>` | `typePassword(_:submit:)` | `internal` | 1 |
| `<top-level>` | `releaseAllInputs()` | `internal` | 1 |
| `<top-level>` | `writeClipboard(_:paste:)` | `internal` | 1 |
| `<top-level>` | `writeClipboardImage(_:paste:)` | `internal` | 1 |
| `<top-level>` | `isInternalClipboardChangeCount(_:)` | `internal` | 1 |
| `StatsMessage` | `encode(to:)` | `public` | 11 |
| `ClientControlMessage (static)` | `parse(jsonText:)` | `public` | 80 |

### `macos/Sources/JustRemoteCore/QUICServer.swift` (33)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `QUICCertificateManager (static)` | `derTLV(_:_:)` | `private` | 12 |
| `QUICCertificateManager (static)` | `derSeq(_:)` | `private` | 1 |
| `QUICCertificateManager (static)` | `derSet(_:)` | `private` | 1 |
| `QUICCertificateManager (static)` | `derInt(_:)` | `private` | 6 |
| `QUICCertificateManager (static)` | `derOID(_:)` | `private` | 11 |
| `QUICCertificateManager (static)` | `derUTCTime(_:)` | `private` | 7 |
| `QUICClientSession.StreamState` | `popNext(for:)` | `internal` | 16 |
| `QUICClientSession.StreamState` | `detachAndClear()` | `internal` | 8 |
| `QUICClientSession` | `recordActivity()` | `public` | 1 |
| `QUICClientSession` | `recordRTT(ms:)` | `public` | 1 |
| `QUICClientSession` | `sendPing()` | `public` | 1 |
| `QUICClientSession` | `attachStream(role:connection:)` | `internal` | 17 |
| `QUICClientSession` | `sendText(_:)` | `public` | 16 |
| `QUICClientSession` | `sendBinary(_:priority:)` | `public` | 3 |
| `QUICClientSession` | `sendBinaryWithOutcome(_:priority:)` | `public` | 27 |
| `QUICClientSession` | `discardPendingCrisp()` | `public` | 3 |
| `QUICClientSession` | `close(code:reason:)` | `public` | 27 |
| `QUICClientSession` | `markClosedCleanly()` | `public` | 4 |
| `QUICClientSession` | `markClosed(_:)` | `public` | 11 |
| `QUICClientSession` | `performSend(on:kind:payload:role:)` | `private` | 9 |
| `QUICClientSession` | `handleStreamSendCompleted(role:error:)` | `private` | 15 |
| `QUICServer.PendingGroupContext` | `cancel()` | `internal` | 11 |
| `QUICServer` | `start(preferredPort:)` | `public` | 10 |
| `QUICServer` | `stop()` | `public` | 10 |
| `QUICServer` | `startListener(certManager:port:)` | `private` | 37 |
| `QUICServer` | `handleNewConnectionGroup(_:certSHA256:)` | `private` | 24 |
| `QUICServer` | `removePendingGroup(id:)` | `private` | 3 |
| `QUICServer` | `handleIncomingStream(_:in:)` | `private` | 24 |
| `QUICServer` | `routeStreamRole(_:connection:in:)` | `private` | 37 |
| `QUICServer` | `handleAuthResponse(_:controlConnection:in:)` | `private` | 64 |
| `QUICServer` | `startSessionReadLoop(on:session:)` | `private` | 18 |
| `QUICServer` | `readNextFrame(on:completion:)` | `private` | 17 |
| `QUICServer` | `readExact(on:count:buffer:allowCleanEOFAtStart:completion:)` | `private` | 27 |

### `macos/Sources/JustRemoteCore/QUICWire.swift` (15)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `QUICFraming (static)` | `encodeHeader(kind:payloadLength:)` | `public` | 10 |
| `QUICFraming (static)` | `encodeFrame(kind:payload:)` | `public` | 5 |
| `QUICFraming (static)` | `encodeJSONFrame(_:)` | `public` | 6 |
| `QUICFraming (static)` | `decodeHeader(_:)` | `public` | 9 |
| `QUICFraming (static)` | `deriveTokenKey(_:)` | `public` | 3 |
| `QUICFraming (static)` | `hmacHex(pairingToken:message:)` | `private` | 3 |
| `QUICFraming (static)` | `clientProof(pairingToken:serverNonce:clientNonce:certSHA256:)` | `public` | 3 |
| `QUICFraming (static)` | `computeClientProof(pairingToken:serverNonce:clientNonce:certSHA256:)` | `public` | 3 |
| `QUICFraming (static)` | `serverProof(pairingToken:clientNonce:serverNonce:certSHA256:)` | `public` | 3 |
| `QUICFraming (static)` | `computeServerProof(pairingToken:clientNonce:serverNonce:certSHA256:)` | `public` | 3 |
| `QUICFraming (static)` | `hexEncode(_:)` | `public` | 9 |
| `QUICFraming (static)` | `isValidCertSHA256Hex(_:)` | `public` | 5 |
| `QUICFraming (static)` | `randomNonceHex(byteCount:)` | `public` | 6 |
| `QUICFraming (static)` | `constantTimeEqual(_:_:)` | `public` | 4 |
| `QUICFraming (static)` | `fileChunkPacingNanoseconds(rttMs:queueSaturated:)` | `public` | 5 |

### `macos/Sources/JustRemoteCore/RemoteEngine.swift` (184)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `AdaptiveLinkController (static)` | `minBitrateBps(for:)` | `public` | 4 |
| `AdaptiveLinkController (static)` | `owdThresholdMs(forBaselineRTTMs:owdJitterMs:)` | `public` | 5 |
| `AdaptiveLinkController.ResolutionTier (static)` | `<(_:_:)` | `public` | 1 |
| `AdaptiveLinkController` | `update(droppedFrames:queueSaturated:rttMs:elapsedSeconds:deliveredVideoBps:deliveryLimited:smoothDelivery:queueDelayMs:owdConsecutiveElevated:owdJitterMs:)` | `public` | 67 |
| `AdaptiveLinkController` | `recordImmediateDrop()` | `public` | 5 |
| `AdaptiveLinkController` | `backOff(deliveredVideoBps:)` | `private` | 7 |
| `AdaptiveLinkController` | `recordMeasuredTransfer(bps:rttMs:)` | `public` | 20 |
| `AdaptiveLinkController` | `encodingProfile(quality:)` | `public` | 17 |
| `ClientStreamTracker.SkippedFrameState` | `merge(dirtyRects:)` | `internal` | 7 |
| `ClientStreamTracker.CodecFallbackLevel (static)` | `<(_:_:)` | `internal` | 1 |
| `ClientStreamTracker.State` | `nextID()` | `internal` | 5 |
| `ClientStreamTracker.State` | `requestCrisp()` | `internal` | 1 |
| `ClientStreamTracker.State` | `evictPendingCrisp()` | `internal` | 4 |
| `ClientStreamTracker.State (static)` | `emaBlend(_:sample:alpha:)` | `internal` | 3 |
| `ClientStreamTracker.State (static)` | `round1(_:)` | `internal` | 1 |
| `ClientStreamTracker.State` | `recordEncodeEMA(_:)` | `internal` | 4 |
| `ClientStreamTracker.State` | `resetOWDWindow(_:now:reanchor:)` | `internal` | 5 |
| `ClientStreamTracker` | `currentDiagnosticSummary()` | `internal` | 8 |
| `ClientStreamTracker` | `currentEncodingProfile(quality:)` | `internal` | 3 |
| `ClientStreamTracker` | `applyClientCapabilities(_:)` | `internal` | 8 |
| `ClientStreamTracker` | `getOrCreateVideoEncoder()` | `internal` | 3 |
| `ClientStreamTracker` | `resetForTargetSwitch()` | `internal` | 12 |
| `ClientStreamTracker` | `recordEncodeFailure(currentCodec:)` | `internal` | 14 |
| `ClientStreamTracker` | `recordEncodeSuccess(bitrateBps:)` | `internal` | 6 |
| `ClientStreamTracker` | `forceKeyframeAfterDrop()` | `internal` | 1 |
| `ClientStreamTracker` | `takeVideoFrameOptions()` | `internal` | 1 |
| `ClientStreamTracker` | `markKeyframeDelivered()` | `internal` | 1 |
| `ClientStreamTracker` | `markForcedCrispPending()` | `internal` | 1 |
| `ClientStreamTracker` | `bumpCrispToken()` | `internal` | 1 |
| `ClientStreamTracker` | `setViewport(_:)` | `internal` | 1 |
| `ClientStreamTracker` | `setQualityMode(_:)` | `internal` | 1 |
| `ClientStreamTracker` | `setRequestedCursorVisible(_:)` | `internal` | 1 |
| `ClientStreamTracker` | `shouldEmitCrisp(forToken:)` | `internal` | 1 |
| `ClientStreamTracker` | `beginCrispSnapshot()` | `internal` | 1 |
| `ClientStreamTracker` | `unregisterCrispInFlight(frameId:)` | `internal` | 1 |
| `ClientStreamTracker` | `shutdown()` | `internal` | 1 |
| `ClientStreamTracker` | `setPiPMode(_:)` | `internal` | 13 |
| `ClientStreamTracker` | `shouldSendCursor(_:)` | `internal` | 9 |
| `ClientStreamTracker` | `recordInputCrispDelayMs(baseDelayMs:now:maxCoalesceMs:)` | `internal` | 13 |
| `ClientStreamTracker` | `scheduleCrisp(token:delayMs:send:)` | `internal` | 7 |
| `ClientStreamTracker` | `reserveDynamicFrameWithSkipped(dirtyRects:now:sentTimeUs:microDirtyDisplaySize:microDirtyPadding:)` | `internal` | 32 |
| `ClientStreamTracker` | `deferMicroDirtyPatch(frameId:dirtyRects:)` | `internal` | 8 |
| `ClientStreamTracker` | `markDynamicDispatchTime(frameId:videoBytes:now:sentTimeUs:)` | `internal` | 11 |
| `ClientStreamTracker` | `registerCrispInFlight(frameId:bytes:now:)` | `internal` | 8 |
| `ClientStreamTracker` | `recordDynamicSent(frameId:bytes:accepted:codec:encodeMs:videoCodec:discardedPendingCrisp:)` | `internal` | 20 |
| `ClientStreamTracker` | `recordMicroDirtyPatchSent(frameId:bytes:accepted:dirtyRect:queuedInPendingCrisp:overwrotePendingCrisp:encodeMs:)` | `internal` | 21 |
| `ClientStreamTracker` | `recordCrispSent(frameId:bytes:crispMs:token:queuedInPendingCrisp:overwrotePendingCrisp:)` | `internal` | 21 |
| `ClientStreamTracker` | `handleAck(frameId:recvTimeUs:now:)` | `internal` | 85 |
| `ClientStreamTracker` | `recordPingRTT(ms:)` | `internal` | 4 |
| `ClientStreamTracker` | `sampleStats(now:)` | `internal` | 60 |
| `RemoteEngine.ObserverBag` | `add(center:token:)` | `internal` | 1 |
| `RemoteEngine.ObserverBag` | `removeAll()` | `internal` | 4 |
| `RemoteEngine (static)` | `formatStatusSummary(isRunning:isPaused:clientCount:isChinese:)` | `public` | 5 |
| `RemoteEngine` | `pairingURL(mode:)` | `public` | 9 |
| `RemoteEngine` | `start()` | `public` | 20 |
| `RemoteEngine` | `stop()` | `public` | 24 |
| `RemoteEngine` | `toggleRunning()` | `public` | 3 |
| `RemoteEngine` | `regenerateToken()` | `public` | 6 |
| `RemoteEngine (static)` | `checkSystemPermissions()` | `public` | 3 |
| `RemoteEngine` | `refreshPermissions()` | `public` | 1 |
| `RemoteEngine` | `requestScreenRecordingPermission()` | `public` | 1 |
| `RemoteEngine` | `openScreenRecordingSettings()` | `public` | 3 |
| `RemoteEngine` | `openAccessibilitySettings()` | `public` | 3 |
| `RemoteEngine` | `refreshNetwork()` | `public` | 8 |
| `RemoteEngine` | `refreshTargets()` | `public` | 4 |
| `RemoteEngine` | `performTargetSwitch(_:)` | `private` | 8 |
| `RemoteEngine` | `selectTarget(_:)` | `public` | 4 |
| `RemoteEngine` | `setKeepAwakeEnabled(_:)` | `public` | 1 |
| `RemoteEngine` | `disconnectClient(id:)` | `public` | 1 |
| `RemoteEngine` | `setAudioEnabled(_:muteMac:)` | `public` | 11 |
| `RemoteEngine` | `setPrivacyModeEnabled(_:reason:)` | `public` | 21 |
| `RemoteEngine` | `logAudioMuteOutcome(_:)` | `private` | 12 |
| `RemoteEngine` | `syncMacSpeakerMuteState()` | `private` | 8 |
| `RemoteEngine` | `triggerLocalPrivacyEmergencyUnlock()` | `public` | 1 |
| `RemoteEngine` | `broadcastPrivacyState(enabled:reason:)` | `private` | 3 |
| `RemoteEngine` | `disablePrivacyAndAudioSafely(expectedLifecycleGen:)` | `private` | 18 |
| `RemoteEngine` | `wireCallbacks()` | `private` | 38 |
| `RemoteEngine` | `handleStreamInterrupted(target:)` | `private` | 34 |
| `RemoteEngine` | `startRepeatingTask(intervalNs:action:)` | `private` | 8 |
| `RemoteEngine` | `startBackgroundLoops()` | `private` | 6 |
| `RemoteEngine` | `pollAndPushSystemCursorIfNeeded()` | `private` | 7 |
| `RemoteEngine` | `updateStreamCursorAndEngineSummary()` | `private` | 15 |
| `RemoteEngine` | `syncActiveClient()` | `private` | 27 |
| `RemoteEngine` | `handleClientConnected(_:)` | `private` | 53 |
| `RemoteEngine` | `handleClientDisconnected(wasCleanClose:previousTracker:)` | `private` | 27 |
| `RemoteEngine` | `preferredFallbackDisplayID(in:)` | `private` | 12 |
| `RemoteEngine` | `resetActiveTargetToMainDisplayIfWindow()` | `private` | 4 |
| `RemoteEngine` | `disableVirtualDisplayIfActive()` | `private` | 5 |
| `RemoteEngine` | `syncConnectedClientsList()` | `private` | 6 |
| `RemoteEngine` | `syncPiPModeState()` | `private` | 4 |
| `RemoteEngine` | `updateSleepPreventionState()` | `private` | 8 |
| `RemoteEngine` | `applyCatalog(_:broadcast:)` | `private` | 7 |
| `RemoteEngine` | `setAutoLockOnDisconnectEnabled(_:)` | `public` | 5 |
| `RemoteEngine` | `cancelAutoLockGraceTask()` | `private` | 1 |
| `RemoteEngine` | `scheduleAutoLockOnDisconnectIfNeeded(wasCleanClose:)` | `private` | 11 |
| `RemoteEngine` | `performAutoLockIfEligible()` | `private` | 6 |
| `RemoteEngine` | `refreshMicDriverStatus(notifyClient:)` | `public` | 9 |
| `RemoteEngine` | `installVirtualMicDriver()` | `public` | 1 |
| `RemoteEngine` | `uninstallVirtualMicDriver()` | `public` | 1 |
| `RemoteEngine` | `updateVirtualMicDriver(install:)` | `private` | 36 |
| `RemoteEngine (static)` | `sanitizedMicDriverErrorSummary(_:)` | `private` | 9 |
| `RemoteEngine (static)` | `isScreenLocked()` | `public` | 3 |
| `RemoteEngine` | `startSystemObservers()` | `private` | 15 |
| `RemoteEngine` | `reg(_:_:_:)` | `internal` | 6 |
| `RemoteEngine` | `stopSystemObservers()` | `private` | 4 |
| `RemoteEngine` | `makeInputFocusProbeCallbacks(for:)` | `private` | 11 |
| `RemoteEngine` | `startInputFocusPollingIfNeeded()` | `private` | 10 |
| `RemoteEngine` | `stopInputFocusPolling()` | `private` | 4 |
| `RemoteEngine` | `scheduleClickInputFocusProbe(atX:y:session:)` | `private` | 8 |
| `RemoteEngine` | `handleScreenLockStateChanged(locked:)` | `private` | 5 |
| `RemoteEngine` | `scheduleVirtualDisplayMirrorHealthCheck()` | `private` | 15 |
| `RemoteEngine` | `handleSystemDidWake()` | `private` | 7 |
| `RemoteEngine` | `scheduleRecovery(maxAttempts:baseDelayMs:shouldContinue:attempt:clearSlot:)` | `private` | 19 |
| `RemoteEngine` | `scheduleQUICRecovery(reason:)` | `private` | 15 |
| `RemoteEngine` | `scheduleListenerRecovery(reason:)` | `private` | 18 |
| `RemoteEngine (static)` | `readMacSystemTrackpadPreferences()` | `public` | 12 |
| `RemoteEngine` | `resolvePeerTailscaleRelay(remoteIP:)` | `private` | 17 |
| `RemoteEngine` | `makeHelloJSONData(transport:remoteIP:wireProtocol:)` | `private` | 21 |
| `RemoteEngine` | `handleCapturedAudio(_:)` | `private` | 10 |
| `RemoteEngine` | `handleCapturedFrame(_:)` | `private` | 4 |
| `RemoteEngine` | `syncWindowBoundsIfNeeded(throttled:)` | `private` | 11 |
| `RemoteEngine` | `sendDynamicFrame(_:to:catchUpRect:replaySkipped:)` | `private` | 123 |
| `RemoteEngine` | `scheduleAdaptiveCrispTile(for:isFirstFrame:expectedToken:)` | `private` | 4 |
| `RemoteEngine (static)` | `resolvedCrispSettleDelayMs(isFirstFrame:rttMs:quality:)` | `public` | 6 |
| `RemoteEngine (static)` | `fileFetchChunkPacingNs(rttMs:queueSaturated:)` | `public` | 3 |
| `RemoteEngine (static)` | `preferredVideoCodec(for:)` | `public` | 5 |
| `RemoteEngine (static)` | `resolvedVideoCodec(for:bitrateBps:forceStandardHEVCFallback:forceH264Fallback:currentCodec:)` | `public` | 11 |
| `RemoteEngine (static)` | `maxInFlightDynamic(forRTTMs:)` | `public` | 4 |
| `RemoteEngine (static)` | `inFlightDynamicExpirySeconds(forRTTMs:)` | `public` | 4 |
| `RemoteEngine (static)` | `resolvedVideoMaxLongEdge(sourceLongEdge:viewport:profile:)` | `public` | 9 |
| `RemoteEngine (static)` | `resolvedCrispLimits(viewport:profile:)` | `public` | 4 |
| `RemoteEngine` | `scheduleInputCrispSettle(for:noteCaptureInput:)` | `private` | 6 |
| `RemoteEngine` | `scheduleCrispTile(for:delayMs:expectedToken:forced:)` | `private` | 41 |
| `RemoteEngine` | `publishPeriodicStats()` | `private` | 14 |
| `RemoteEngine` | `activeTracker(for:)` | `private` | 3 |
| `RemoteEngine` | `handleIncomingBinary(session:data:)` | `private` | 6 |
| `RemoteEngine` | `updateCursor(x:y:throttledSync:updateMock:pushMockCursorTo:)` | `private` | 12 |
| `RemoteEngine` | `scheduleOverlayDismissOnClick(session:)` | `private` | 5 |
| `RemoteEngine` | `applyClientCapabilities(_:to:)` | `private` | 6 |
| `RemoteEngine` | `handleIncomingText(session:text:)` | `private` | 169 |
| `RemoteEngine` | `runFileDrop(id:session:body:)` | `private` | 5 |
| `RemoteEngine` | `sendActionResult(name:ok:message:to:audioEnabled:privacyModeEnabled:autoLockOnDisconnect:micDriverInstalled:micEnabled:)` | `private` | 11 |
| `RemoteEngine` | `invokeDockOverlayAction(name:dockNotification:fallbackCode:fallbackModifiers:session:)` | `private` | 5 |
| `RemoteEngine` | `performKeyComboAction(name:session:run:)` | `private` | 7 |
| `RemoteEngine` | `handleHostAction(name:params:session:)` | `private` | 141 |
| `RemoteEngine` | `buildDiagnosticSummary(for:)` | `private` | 9 |
| `RemoteEngine` | `persistDiagnosticsSnapshot(tracker:preformatted:)` | `private` | 4 |
| `RemoteEngine` | `enqueueSetVirtualDisplay(params:session:)` | `private` | 11 |
| `RemoteEngine` | `enqueueFocusAction(_:)` | `private` | 8 |
| `RemoteEngine` | `handleSetVirtualDisplay(params:session:assignedVDGen:)` | `private` | 165 |
| `RemoteEngine` | `teardownVirtualDisplayAndRestorePhysicalDisplay(fallbackDisplayID:expectedVDGen:sleepBeforeRestore:)` | `private` | 18 |
| `RemoteEngine` | `isActiveContext(vdGen:focusGen:session:requireFocusMode:requireOverlay:)` | `private` | 10 |
| `RemoteEngine` | `handleSetWindowFocusMode(params:session:)` | `private` | 27 |
| `RemoteEngine` | `clearFocusOverlayState()` | `private` | 6 |
| `RemoteEngine` | `disableWindowFocusMode()` | `private` | 1 |
| `RemoteEngine` | `publishSwitchedTargetCatalog(_:syncLiveBounds:)` | `private` | 6 |
| `RemoteEngine` | `currentFrontmostRegularAppPID()` | `private` | 5 |
| `RemoteEngine` | `isSystemFocusOverlayActive()` | `private` | 3 |
| `RemoteEngine` | `dispatchKeyInFocusMode(resolved:modifiers:isCombo:session:)` | `private` | 16 |
| `RemoteEngine` | `enterFocusOverlayAndSwitchToDisplay(session:)` | `private` | 9 |
| `RemoteEngine` | `handleSystemOverlayAction(name:session:invoke:dismiss:)` | `private` | 18 |
| `RemoteEngine` | `handleSpotlightKeyInFocusMode(code:modifiers:isCombo:session:)` | `private` | 6 |
| `RemoteEngine` | `switchCaptureToDisplayForOverlay(session:)` | `private` | 10 |
| `RemoteEngine` | `scheduleFocusOverlayDismissCheck(delayMs:preferPreOverlayWindow:session:)` | `private` | 10 |
| `RemoteEngine` | `restoreFocusAfterOverlay(session:preferPreOverlayWindow:)` | `private` | 14 |
| `RemoteEngine` | `selectPreferredFocusWindow(in:preferredPID:preferWindowID:fallbackWindowID:)` | `private` | 10 |
| `RemoteEngine` | `startFrontmostAppObserverIfNeeded()` | `private` | 11 |
| `RemoteEngine` | `stopFrontmostAppObserver()` | `private` | 1 |
| `RemoteEngine` | `scheduleAutoFollowFrontmostWindow(preferredPID:)` | `private` | 32 |
| `RemoteEngine` | `focusWindowInternal(windowID:reqW:reqH:actionName:session:sendActionResult:requireFocusMode:)` | `private` | 73 |
| `RemoteEngine` | `waitForDisplayBoundsSettle(displayID:expectedWidth:expectedHeight:expectedFocusGen:expectedVDGen:)` | `private` | 14 |
| `RemoteEngine` | `applyVirtualDisplayAndAttachMirror(logicalWidth:logicalHeight:physicalDisplayID:expectedVDGen:expectedFocusGen:session:logTag:)` | `private` | 42 |
| `RemoteEngine` | `resizeVirtualDisplayForFocusMode(targetWidth:targetHeight:expectedFocusGen:expectedVDGen:session:logTag:)` | `private` | 13 |
| `RemoteEngine` | `fitWindowWithScreenSettleRetry(window:reqW:reqH:displayID:maxVisibleHeight:expectedFocusGen:expectedVDGen:session:)` | `private` | 32 |
| `RemoteEngine` | `applyPostSettleFocusAdjustment(window:outcome:reqW:reqH:displayID:visBounds:expectedFocusGen:expectedVDGen:session:)` | `private` | 38 |
| `RemoteEngine` | `exitWindowFocusInternal(actionName:session:)` | `private` | 26 |
| `RemoteEngine (static)` | `sendCoreDockNotification(_:)` | `public` | 3 |
| `RemoteEngine` | `startClipboardWatcherIfNeeded()` | `private` | 18 |
| `RemoteEngine` | `stopClipboardWatcher()` | `private` | 5 |
| `RemoteEngine` | `offerClipboardFileForTesting(url:)` | `public` | 1 |
| `RemoteEngine` | `registerAndBroadcastFileOffer(url:)` | `private` | 14 |
| `RemoteEngine` | `handleFileFetchRequest(id:session:)` | `private` | 50 |
| `RemoteEngine` | `encodeJSONString(_:)` | `private` | 3 |
| `RemoteEngine` | `sendEncodable(_:to:)` | `private` | 3 |

### `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` (18)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `ProcessFailSafe (static)` | `deferSignalsToCaller()` | `public` | 14 |
| `ProcessFailSafe (static)` | `installIfNeeded()` | `public` | 32 |
| `ProcessFailSafe (static)` | `restoreAll()` | `public` | 6 |
| `VirtualDisplayManager (static)` | `isVirtualDisplay(_:)` | `public` | 3 |
| `VirtualDisplayManager (static)` | `shouldCaptureNativePhysicalSize(mirrorsDisplayID:primaryDisplayID:isVirtual:)` | `public` | 7 |
| `VirtualDisplayManager (static)` | `isMirrorRelationshipActive(physicalID:virtualID:)` | `public` | 10 |
| `VirtualDisplayManager (static)` | `resolvePhysicalDisplayID(preferred:onlineDisplays:mainDisplayID:isVirtual:isBuiltin:)` | `public` | 24 |
| `VirtualDisplayManager (static)` | `emergencyRestoreAllMirrors()` | `public` | 7 |
| `VirtualDisplayManager (static)` | `clampLogicalSize(width:height:)` | `public` | 26 |
| `VirtualDisplayManager` | `enableOrResize(logicalWidth:logicalHeight:)` | `public` | 71 |
| `VirtualDisplayManager` | `attachMirrorAndPinHiDPIMode(physicalDisplayID:requireHiDPI:)` | `public` | 62 |
| `VirtualDisplayManager` | `rollback()` | `internal` | 4 |
| `VirtualDisplayManager` | `liveDimensions()` | `public` | 5 |
| `VirtualDisplayManager` | `disable(preservePhysicalSizeCache:)` | `public` | 11 |
| `VirtualDisplayManager (static)` | `withDisplayConfig(_:)` | `private` | 9 |
| `VirtualDisplayManager (static)` | `findBestHiDPIMode(for:spec:requireHiDPI:)` | `private` | 22 |
| `VirtualDisplayManager` | `rank(_:)` | `internal` | 10 |
| `VirtualDisplayManager (static)` | `unmirrorPhysicalDisplay(_:)` | `private` | 5 |

### `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` (33)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `<top-level>` | `isDriverInstalled()` | `internal` | 1 |
| `<top-level>` | `currentDefaultInputDeviceUID()` | `internal` | 1 |
| `<top-level>` | `setDefaultInputDevice(uid:)` | `internal` | 1 |
| `<top-level>` | `fallbackInputDeviceUID(excludingUIDs:)` | `internal` | 1 |
| `<top-level>` | `startSinkOutput(renderCallback:)` | `internal` | 1 |
| `<top-level>` | `stopSinkOutput()` | `internal` | 1 |
| `<top-level>` | `fallbackInputDeviceUID(excludingUIDs:)` | `internal` | 1 |
| `CoreAudioVirtualMicBackend.ActiveAudioUnitBox` | `stopAndDispose()` | `internal` | 1 |
| `CoreAudioVirtualMicBackend` | `isDriverInstalled()` | `public` | 4 |
| `CoreAudioVirtualMicBackend` | `currentDefaultInputDeviceUID()` | `public` | 4 |
| `CoreAudioVirtualMicBackend` | `setDefaultInputDevice(uid:)` | `public` | 6 |
| `CoreAudioVirtualMicBackend` | `fallbackInputDeviceUID(excludingUIDs:)` | `public` | 12 |
| `CoreAudioVirtualMicBackend` | `startSinkOutput(renderCallback:)` | `public` | 33 |
| `CoreAudioVirtualMicBackend` | `check(_:)` | `internal` | 1 |
| `CoreAudioVirtualMicBackend` | `stopSinkOutput()` | `public` | 3 |
| `CoreAudioVirtualMicBackend (static)` | `translateUIDToDeviceID(_:)` | `public` | 3 |
| `VirtualMicBridge (static)` | `emergencyRestoreDefaultInput()` | `public` | 6 |
| `VirtualMicBridge (static)` | `restoreDefaultInput(savedUID:using:)` | `private` | 7 |
| `VirtualMicBridge.AudioRingBuffer` | `reset()` | `internal` | 1 |
| `VirtualMicBridge.AudioRingBuffer` | `enqueuePCMS16LE(_:)` | `internal` | 26 |
| `VirtualMicBridge.AudioRingBuffer` | `pullInto(_:frameCount:)` | `internal` | 16 |
| `VirtualMicBridge` | `enable(switchDefaultInput:)` | `public` | 16 |
| `VirtualMicBridge` | `disable()` | `public` | 11 |
| `VirtualMicBridge` | `enqueuePCMS16LE(_:)` | `public` | 1 |
| `VirtualMicBridge` | `pullSamplesForTesting(frameCount:)` | `public` | 5 |
| `VirtualMicBridge (static)` | `locateBundledDriverURL()` | `public` | 6 |
| `VirtualMicBridge (static)` | `shellSingleQuoted(_:)` | `private` | 1 |
| `VirtualMicBridge (static)` | `runAdminShellCommand(_:)` | `private` | 13 |
| `VirtualMicBridge (static)` | `buildInstallDriverShellCommand(sourcePath:destinationPath:)` | `public` | 5 |
| `VirtualMicBridge (static)` | `buildUninstallDriverShellCommand(destinationPath:)` | `public` | 3 |
| `VirtualMicBridge (static)` | `isUserAuthorizationCanceledError(_:)` | `public` | 4 |
| `VirtualMicBridge (static)` | `installBundledDriver()` | `public` | 4 |
| `VirtualMicBridge (static)` | `uninstallSystemDriver()` | `public` | 3 |

### `macos/Sources/JustRemoteCore/WebSocketServer.swift` (63)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `WebSocketCodec (static)` | `computeAcceptKey(for:)` | `public` | 4 |
| `WebSocketCodec (static)` | `encodeHeader(opcode:payloadLength:fin:masked:)` | `public` | 18 |
| `WebSocketCodec (static)` | `encode(opcode:payload:fin:maskKey:)` | `public` | 19 |
| `WebSocketCodec (static)` | `decode(from:maxPayloadBytes:)` | `public` | 55 |
| `WebSocketFrameAssembler` | `ingest(_:)` | `public` | 26 |
| `WebSocketFrameAssembler` | `makeDataEvent(opcode:payload:)` | `private` | 7 |
| `HTTPRequestHead` | `header(_:)` | `public` | 1 |
| `HTTPRequestHead (static)` | `parse(from:)` | `public` | 26 |
| `<top-level>` | `recordRTT(ms:)` | `internal` | 1 |
| `<top-level>` | `sendText(_:)` | `internal` | 1 |
| `<top-level>` | `sendBinary(_:priority:)` | `internal` | 1 |
| `<top-level>` | `sendBinaryWithOutcome(_:priority:)` | `internal` | 1 |
| `<top-level>` | `discardPendingCrisp()` | `internal` | 1 |
| `<top-level>` | `close(code:reason:)` | `internal` | 1 |
| `<top-level>` | `markClosed(_:)` | `internal` | 1 |
| `<top-level>` | `sendPing()` | `internal` | 1 |
| `SessionQueueCore` | `enqueueControl(_:maxCount:)` | `internal` | 1 |
| `SessionQueueCore` | `enqueueVideo(_:)` | `internal` | 5 |
| `SessionQueueCore` | `enqueueCrisp(_:)` | `internal` | 6 |
| `SessionQueueCore` | `enqueueCrispPatch(_:)` | `internal` | 5 |
| `SessionQueueCore` | `discardPendingCrisp()` | `internal` | 5 |
| `SessionQueueCore` | `enqueueAudio(_:maxCount:)` | `internal` | 4 |
| `SessionQueueCore` | `clearQueues()` | `internal` | 3 |
| `<top-level>` | `startNWListener(_:queue:fallbackPort:label:onReady:onRuntimeFailure:)` | `internal` | 29 |
| `WebSocketClientSession` | `recordActivity()` | `internal` | 1 |
| `WebSocketClientSession` | `recordRTT(ms:)` | `public` | 1 |
| `WebSocketClientSession` | `activateE2EE(_:)` | `internal` | 1 |
| `WebSocketClientSession` | `e2eeSession()` | `internal` | 1 |
| `WebSocketClientSession` | `sendHandshakeText(_:)` | `internal` | 3 |
| `WebSocketClientSession` | `sendText(_:)` | `public` | 1 |
| `WebSocketClientSession` | `sendBinary(_:priority:)` | `public` | 3 |
| `WebSocketClientSession` | `sendBinaryWithOutcome(_:priority:)` | `public` | 15 |
| `WebSocketClientSession` | `discardPendingCrisp()` | `public` | 1 |
| `WebSocketClientSession` | `sendPing()` | `public` | 5 |
| `WebSocketClientSession` | `sendPong(payload:)` | `internal` | 1 |
| `WebSocketClientSession` | `handlePong()` | `internal` | 5 |
| `WebSocketClientSession` | `close(code:reason:)` | `public` | 23 |
| `WebSocketClientSession` | `markClosed(_:)` | `public` | 11 |
| `WebSocketClientSession` | `enqueueReliable(_:)` | `private` | 9 |
| `WebSocketClientSession` | `scheduleSealAndSend(_:e2ee:)` | `private` | 17 |
| `WebSocketClientSession (static)` | `encodeWireItem(_:e2ee:)` | `private` | 13 |
| `WebSocketClientSession` | `handleSendCompleted(error:)` | `private` | 13 |
| `WebSocketServer` | `start()` | `public` | 45 |
| `WebSocketServer` | `stop()` | `public` | 8 |
| `WebSocketServer` | `broadcastText(_:)` | `public` | 1 |
| `WebSocketServer` | `disconnectClient(id:reason:)` | `public` | 5 |
| `WebSocketServer` | `disconnectAllClients(reason:)` | `public` | 1 |
| `WebSocketServer` | `activateExternalSession(_:)` | `public` | 1 |
| `WebSocketServer` | `removeExternalSession(id:)` | `public` | 8 |
| `WebSocketServer` | `activate(_:)` | `private` | 10 |
| `WebSocketServer` | `startPingTimer()` | `private` | 14 |
| `WebSocketServer` | `handleNewConnection(_:)` | `private` | 9 |
| `WebSocketServer` | `readHTTPRequest(connection:remoteIP:buffer:headerTimeout:)` | `private` | 23 |
| `WebSocketServer` | `routeHTTPRequest(_:trailingData:connection:remoteIP:)` | `private` | 30 |
| `WebSocketServer` | `handleWebSocketUpgrade(_:trailingData:connection:remoteIP:)` | `private` | 36 |
| `<top-level>` | `sendJSON(_:status:extraHeaders:json:)` | `private` | 3 |
| `<top-level>` | `sendJSONObject(_:_:extraHeaders:headOnly:)` | `private` | 4 |
| `<top-level>` | `sendHTTPResponse(connection:status:contentType:extraHeaders:body:)` | `private` | 7 |
| `WebSocketFrameReader` | `start()` | `internal` | 14 |
| `WebSocketFrameReader` | `cancelAuthTimer()` | `private` | 1 |
| `WebSocketFrameReader` | `receiveNext()` | `private` | 14 |
| `WebSocketFrameReader` | `processBuffer()` | `private` | 43 |
| `WebSocketFrameReader` | `handleAuthResponse(_:handshake:)` | `private` | 24 |

### `macos/Sources/JustRemoteCore/WindowFocusManager.swift` (20)

| Scope | Signature | Access | Lines |
| :--- | :--- | :--- | ---: |
| `WindowFocusManager` | `savedFrame(for:)` | `public` | 1 |
| `WindowFocusManager` | `storeSavedFrame(_:)` | `private` | 4 |
| `WindowFocusManager` | `takeSavedFrame(for:)` | `private` | 5 |
| `WindowFocusManager` | `takeAllSavedFrames()` | `private` | 6 |
| `WindowFocusManager (static)` | `emergencyRestoreAllFrames()` | `public` | 7 |
| `WindowFocusManager (static)` | `computeTargetFrame(requestedWidth:requestedHeight:visibleDisplayBounds:)` | `public` | 17 |
| `WindowFocusManager (static)` | `evaluatePostSettleAdjustment(settledFrame:targetFrame:requestedWidth:requestedHeight:visibleDisplayBounds:currentVirtualDisplaySize:physicalDisplayLogicalHeight:allowVerticalRefit:)` | `public` | 82 |
| `WindowFocusManager (static)` | `clampedOriginInsideDisplay(actualFrame:visibleDisplayBounds:)` | `public` | 9 |
| `WindowFocusManager (static)` | `visibleBounds(fullFrame:screenFrame:visibleScreenFrame:)` | `public` | 16 |
| `WindowFocusManager (static)` | `visibleDisplayBounds(for:)` | `public` | 12 |
| `WindowFocusManager (static)` | `verticalChromeInset(for:isVirtualDisplay:)` | `public` | 11 |
| `WindowFocusManager (static)` | `focusModeVirtualDisplaySize(requestedWidth:requestedHeight:verticalChromeInset:)` | `public` | 11 |
| `WindowFocusManager` | `focusAndFit(window:requestedWidth:requestedHeight:visibleDisplayBounds:)` | `public` | 49 |
| `WindowFocusManager` | `clampOriginInsideDisplayIfNeeded(window:liveFrame:visibleDisplayBounds:)` | `public` | 12 |
| `WindowFocusManager` | `restore(windowID:)` | `public` | 4 |
| `WindowFocusManager` | `restoreAll()` | `public` | 5 |
| `WindowFocusManager (static)` | `restoreSavedFrame(_:)` | `private` | 8 |
| `WindowFocusManager (static)` | `locateAXWindow(pid:windowID:title:expectedFrame:)` | `public` | 28 |
| `WindowFocusManager (static)` | `applyAXFrame(_:frame:)` | `private` | 10 |
| `WindowFocusManager (static)` | `clampAXOriginIfNeeded(_:actualFrame:visibleDisplayBounds:)` | `private` | 10 |
