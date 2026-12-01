# HEMMA – Technical Architecture

## Product decisions (locked)
- Name: HEMMA
- Platform: iPhone first
- Distribution: sideloaded IPA as the first delivery
- Smart-home source: Apple HomeKit
- Accessory ecosystem: Matter accessories already paired to Apple Home
- Visual direction: combination of the five supplied references; dark premium
- Widget: room buttons plus a large primary all-lights button

## System boundaries
HEMMA is a controller and presentation layer over the user's existing Apple Home. It does not replace Apple Home, act as a Matter commissioner, or create a separate accessory database.

SwiftUI screens -> Feature/domain layer -> HomeKit adapter -> Apple Home (including supported Matter accessories).

## Core engineering rules
1. HomeKit is the source of truth. Do not maintain a competing copy of device state.
2. Discover capabilities from services and characteristics. Never show dimming, color or color-temperature controls unless the accessory supports them.
3. Distinguish on, off, unavailable and unknown. A missing or stale value must never be presented as confirmed off.
4. A command is pending until HomeKit reports completion. Surface errors; do not optimistically claim success.
5. Bulk all-lights actions target light-capable accessories only, not every switch or outlet.
6. Avoid duplicate writes and serialize conflicting commands per characteristic, including brightness and color controls.
7. Request only permissions needed for the current feature set.
8. Keep the first release local and simple; no backend or account system.

## Initial modules
- App: app lifecycle and root navigation.
- DesignSystem: colors, typography, cards, controls and motion.
- HomeKit: authorization, discovery, observation and commands.
- Features/Dashboard: home summary and favorites.
- Features/Rooms: room list and room detail.
- Features/Devices: accessory list and capability-specific controls.
- Features/Scenes: read and activate supported HomeKit scenes.
- WidgetExtension: widget timeline and App Intents, implemented after core control is stable.
- Tests: domain mapping and command-state tests.

## First release scope
- Read homes and rooms.
- Discover accessories and supported light controls.
- On/off, brightness and color writes with per-characteristic pending-command locking and HomeKit completion/error feedback.
- Brightness where supported.
- Room-level overview.
- Favorite rooms, persisted locally and surfaced on the dashboard.
- Widget with room buttons and a prominent all-lights action, once entitlement and widget execution are validated.

## Widget implementation (current state)
- The WidgetKit extension is implemented in `HEMMAWidget/HEMMAWidget.swift` and provides six direct lighting shortcuts in medium and large widget families.
- Each shortcut invokes `ToggleWidgetLightIntent`; the intent is compiled into both the app and widget targets through `project.yml`.
- HomeKit commands are performed by the intent-side HomeKit manager. Device state is persisted in the shared App Group suite `group.se.hemma.shared`, and the widget timelines are reloaded after a command completes.
- Device state is saved only after a successful HomeKit write. Unknown characteristic values are not converted into a confirmed off state.
- The widget is not yet verified on a signed physical device. App Group entitlement behavior, HomeKit authorization in the intent execution context, widget gallery installation and real accessory response must be tested with the intended sideload signing profile.
- The current implementation is a direct interactive App Intent, not the earlier deep-link proof of concept. The app still contains a legacy hemma://lights/... URL handler for compatibility; the six current widget buttons invoke App Intents directly. Do not describe the direct intent as a verified silent background action until physical-device testing confirms the execution behavior.
- Current shared widget status keys use kind:name. Therefore device and room names must be unique within their respective object types. The app avoids writing ambiguous name-based snapshots, and both app and widget refuse ambiguous name-based toggle targets. A future stable-ID key migration requires a widget configuration migration and must not be introduced as an isolated cache change.

## Explicitly deferred
- Matter commissioning / pairing.
- Cameras and live video.
- Energy analytics unless accessories expose reliable energy characteristics.
- Custom cloud sync.
- Complex automation authoring.
- Apple Watch app.

## Widget implementation constraints (checked against Apple App Intents and WidgetKit documentation, November 2026)
- CI baseline verified from build logs: Xcode 16.4, iOS 18.5 SDK, deployment target iOS 17.0. The current CI SDK predates the newer `supportedModes` runtime API documented in Apple's 2026 App Intents updates. Do not add code using that API until the CI toolchain is upgraded and verified; use the deployment-compatible behavior available in the selected SDK for the proof of concept.
- Interactive widget buttons and toggles invoke App Intents. The intent's asynchronous `perform()` must finish the action and persist any data needed by the next timeline before returning. WidgetKit guarantees a timeline reload after a button or toggle interaction.
- Widget extension code runs in a separate process. App Intent code in the main app bundle can run in the app process; code in an App Intents extension or Widget extension always runs in the background. `supportedModes` expresses preferred runtime modes but is not a guarantee and cannot override extension runtime restrictions.
- For the verified Xcode 16.4 / iOS 18.5 SDK baseline, Apple's interactive-widget guide uses `openAppWhenRun = true` when an App Intent must execute in the app process. The intent implementation must be included in both the app and widget extension targets. This API is deprecated in newer SDKs, so isolate it behind a small compatibility layer if the toolchain is upgraded. Do not use the newer `supportedModes` or `allowedExecutionTargets` APIs until the CI SDK supports the exact declarations and availability we need; the latter is documented as beta in current Apple references.
- A widget `Button` is a good fit for an all-lights action because it doesn't display a persistent on/off state. A widget `Toggle` updates optimistically before its intent finishes; if used, the intent must reconcile the displayed state with the confirmed HomeKit result or restore the prior state and show an error after failure. Do not treat the optimistic animation as proof of a successful HomeKit write.
- On this project's Xcode 16.4 baseline, the documented route for a widget intent to execute HomeKit work in the app process foregrounds HEMMA. This is the first proof-of-concept route because the existing HomeKitStore and authorization already live in the app. A silent background widget action is a separate architecture and must not be claimed until it is proven against the actual SDK, HomeKit authorization and sideloaded build.
- WidgetKit Control widgets have their own execution rules: their action runs in the widget extension's background process. Do not assume `supportedModes` can move a Control widget action into the app process.
- Before choosing a standard interactive widget versus a Control widget, build a minimal proof of concept using the exact CI Xcode SDK and test a real HomeKit write on a physical iPhone with the intended sideload signing profile. If the process cannot access HomeKit reliably, the widget must open HEMMA rather than report a false success.
- Widget timeline content must not imply a live HomeKit state unless it has been read from an authorized HomeKit manager. Unknown or stale values must be labelled as such.
- Keep the first widget iteration conservative: prove an end-to-end all-lights action and confirmed result before adding room-specific controls.
- App Group storage is not assumed for the sideload build. Do not make it a prerequisite until its signing and provisioning implications are validated for the distribution route.
- HomeKit authorization is determined from `HMHomeManager.authorizationStatus`; never infer authorization merely because the homes callback ran.

### Apple documentation reviewed
- [Adopting App Intents to support system experiences](https://developer.apple.com/documentation/appintents/adopting-app-intents-to-support-system-experiences)
- [IntentExecutionTargets](https://developer.apple.com/documentation/appintents/intentexecutiontargets)
- [Configuring the runtime behavior of your app intents](https://developer.apple.com/documentation/appintents/configuring-the-runtime-behavior-of-your-app-intents)
- [AppIntent.supportedModes](https://developer.apple.com/documentation/appintents/appintent/supportedmodes)
