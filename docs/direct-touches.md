About: Direct touches for native macOS applications

# Direct touches, protocol 1

An application may request the individual fingers on **one paired touchscreen** while its chosen window is active. The default is off. Tactile 0.8.0 introduces protocol 1 for macOS 14 and later. It does not inject system touch events. Neither the client nor the sample opens a digitizer, requests Input Monitoring or posts pointer events.

## Operator contract

1. Place an unobstructed app window entirely within the paired, unmirrored display. Enable multi-finger behaviour in Tactile. Use the touch interface with exclusive access. An unknown, mouse-only or ambiguous source cannot be granted. A newly connected device may need a touch and lift before the input source is known.
2. Choose **Set Up Multi-Touch** in the app, then **Continue** in Direct Sliders. If approval is needed, Tactile opens **Tactile • Direct touches** over the requesting window on its paired display. Check the app, publisher and display before choosing **Allow Once** or **Allow & Remember**. Declining leaves the pointer in use.
3. Keep the receiving window in front. Lift all fingers and wait for the ready callback. If setup, the gesture tester or a desktop gesture is using that panel, finish it first.
4. To return to desktop input, disconnect in the receiving app or use **Stop direct touches**. Either Stop suspends automatic return in Direct Sliders until you choose **Reconnect** or start setup again. Lift all fingers. A finger already on the glass must never acquire a different surface. Under **Settings → touchscreen → Direct touches**, **Forget App** also removes the saved approval.

## Guided setup

Include a readable `CFBundleDisplayName` or `CFBundleName` in the signed app. Tactile reads the app name from the signed bundle and the publisher from the Developer ID Application certificate. If either is missing or unreadable, a new approval request ends with `.invalid`. Never ask anyone to paste signing details. Display names do not determine access.

The receiver owns its explanation and install button. The reference implementation is in `DirectSliderDemo/SliderPanel.swift`. Offer ordinary mouse operation if setup is declined. Link the Swift product below. Keep all setup and access decisions in native code.

* Call `await DirectInstallation.check()` for local discovery. An untrusted or unreadable copy stops setup. Ask the operator to check the copy in Finder and move any incomplete installation aside before retrying. Never open or replace it automatically. For an older official copy, use `try await DirectInstallation.open()` and explain **Check for Updates**. Run discovery again after updating.
* Only for `.missing`, explain that **Download & Install Tactile** installs for this account, then call `try await DirectInstallation.downloadAndInstall { stage in … }` from that button. Show checking, downloading, verifying, installing and opening. Report any error and let the operator retry. Cancelling the task before installation discards the staged download. No installation grants permission.
* The installer uses the built-in HTTPS site and release archive, the updater’s redirect rules, size, digest and archive signature checks, Developer ID team and bundle identifier, notarization requirement and version checks. It requires a compatible 0.8.0 or later release. Staging uses a private temporary directory on the destination volume. The quarantined app moves into `~/Applications` without replacing an existing entry. Launch verifies the destination again. If opening fails, the verified copy stays there for the next discovery attempt. There is no password field, privilege escalation or unattended update.
* With a compatible copy, open it only if needed. Let the operator complete any Mac permission prompts and pairing in Tactile. Return to the original view and call `requestAccess(in:)` from the setup action. If pairing is incomplete, explain the required step and offer setup again. Never request Input Monitoring in the receiver.
* When the control window first becomes eligible, call `resumeIfAllowed(in:)` once if Tactile is running. Use `requestAccess(in:)` only after a deliberate first approval action. Once registered, keep the same client alive. Do not call `stop()` on resignation or open another connection on activation.
* If your app starts first, observe Tactile launching through `NSWorkspace`. When your window is eligible, make one silent request. A launch notification can only trigger discovery. Both peers still authenticate each other. Respect Stop and never initiate an approval prompt from a notification.
* If a previously registered window ends with `.device`, discard all contacts and make one silent request while the window is eligible. A saved approval lets the SDK report `.waitingForPanel` when the panel is unplugged or its input source is unknown. Keep the client alive and Stop available. A tap and lift may be needed for identification. The SDK makes a fresh silent request when the panel becomes available. Only `.ready` permits new input. A refusal requires no periodic retry.
* Both setup paths allow 1.5 seconds for the window to settle. On a silent return, if the app is active and the window is key and visible but macOS still reports another app in front, the client waits locally for up to five seconds from the start. A key window alone never authorizes delivery. Automatic returns also wait for pointer release during a foreground drag, with a 30-second overall limit. The SDK makes one request after 50 ms of stable readiness. Tactile independently checks the foreground app, signature, approval and window. A silent request can wait up to four seconds for a desktop gesture to end. Losing focus or calling `stop()` cancels a pending return. The interactive approval panel alone can take focus during a setup request.
* On focus loss, the SDK cancels active contacts and suspends delivery. Registration, slider values, sequence numbers and the authenticated channel survive. On return, use a fresh drag. A tap to bring the window forward never changes a value. No connection prompt or status change is needed on a routine switch.
* `DirectWindowReturn` is for an interrupted initial registration or a replaced surface only. Arm it with a silent callback. It checks foreground readiness locally with a bounded wait. After four scheduled attempts it waits for a new window event. Cancel it on success, Stop, refusal, close or replacement. Never arm it for an ordinary switch on an open channel.
* **Reconnect** uses `resumeIfAllowed(in:)`. A missing approval returns `.rejected` and restores **Set Up Multi-Touch**. A `.firstTouch` response means Tactile needs a tap and lift to identify the panel. A one-session approval expires when its stream ends. Never prompt on a silent return or resume an old finger capture.
* Keep **Stop** available between attempts. Pressing it cancels the scheduled retry and turns off automatic return until you choose **Reconnect** or start setup again.
* Switching away during a retry delay cancels that attempt. On return, a timeout while restoring a previously active window uses the remaining retry budget.
* After a live session times out, Direct Sliders cancels all captures and makes up to three silent attempts to reconnect. The first two delays are 250 ms and 500 ms. The final delay is 4.5 seconds if the preceding attempt timed out during setup, or 1 second if it connected and then dropped. Each attempt requires a foreground window and a matching remembered approval. Only fresh touches can take control. Leaving the window cancels scheduled work. A session lasting at least 30 seconds or an explicit reconnect resets the limit. If all attempts time out, choose **Reconnect**. A timeout while waiting for an approval never repeats the prompt.

The separate setup listener authenticates the foreground process independently of the request payload. A version 1 setup request carries only the surface and whether to ask. An unknown silent request is refused. For an interactive request, Tactile shows the verified identity and display. Remembered approvals live in Tactile’s private data protection keychain group, separate from transferable settings. They match the team, signed identifier, running code hash, touchscreen identity and paired display UUID. Changed code requires fresh approval. When protected storage is unavailable, the one-session option remains. No portable permission token is issued.

Approval authorizes only the requesting channel to register its original surface. The receiver has five seconds to regain focus. The same normal eligibility checks run again before any frame is delivered. For the manual alternative use **Choose an app…** in Tactile’s touchscreen settings and `start(in:)` in the receiver within one minute.

The two Allow buttons become available 0.7 seconds after the panel appears. **Don’t Allow** is available immediately. Declining, switching away from the prompt or letting it time out blocks new prompts from that app and team for one minute. Wait for a fresh operator action before asking again.

You can remove an app’s approval in Settings even while the touchscreen is disconnected. Forgetting the touchscreen also removes all its saved approvals. If Tactile cannot remove them, it keeps the touchscreen listed so you can retry.

If a newer version saved approvals this version cannot read, try updating Tactile first. Only an unreadable record offers **Reset App Approvals** when forgetting a touchscreen. Confirming clears saved approvals for all touchscreens. Pairings and calibration remain intact. You can then retry forgetting the touchscreen. A locked Keychain requires unlocking and retrying.

During interactive setup, Tactile sends `.presentingApproval` once the panel is on screen. Only then does the SDK yield activation to the authenticated Tactile process. This message never grants access. The SDK rejects a duplicate presentation or a presentation during silent setup. A saved approval skips presentation. Bring the original control window back on approval and keep its geometry stable. Switching to an unrelated app dismisses the prompt. A pending setup refusal is about access and should be explained separately from finger rejection during a live session.

## If Use Manual Grant does not start a session

This button consumes a manual grant. To request a new approval in the sample, use **Set Up Multi-Touch** instead.

The minute starts when Tactile grants access. **Waiting for the app** means the local listener is open. It does not confirm that an app has connected. A button click in the receiver has to reach its action handler, pass the local window checks and open the socket before either process can verify the other. The listener remains available if an incoming peer fails verification. Once a verified client connects, the listener closes and only that connection can finish registration.

The tap on **Use Manual Grant** belongs to the desktop. Tactile checks immediately and, if that gesture is still settling or a window still covers the controls, checks again on the connection heartbeat for up to one second. No direct contact is delivered during this interval. Keep the receiver in front and wait for **Direct** before starting a new group. A lost connection, focus change or invalid mapping stops the handoff. Once connected, any new obstruction cancels direct delivery immediately on detection.

When troubleshooting the slider sample, check the last successful stage before trying again.

- If the picker does not appear on a newly connected screen, tap a blank area of that screen and lift once. Tactile needs a contact from the multi-touch interface to identify it.
- If a tap on **Use Manual Grant** reports `.busy`, let the desktop gesture finish. A tap can still be settling after you lift your finger. For a mouse-only check, grant access again, then use the mouse for **Use Manual Grant**.
- For a focus failure, bring the receiving window to the front. For a geometry failure, move the whole window onto the paired display.
- For a coverage failure, show the whole slider area and move any overlapping windows aside. AppKit can report a visible rectangle larger than the control. The SDK requires that rectangle to contain the entire control and registers only the control’s bounds. If the log already says **Client window and surface validated**, the service separately checks the windows in front of the registered area. Both checks can report `.covered`.
- If the channel closed after the two apps authenticated, choose the app again in Tactile before pressing **Use Manual Grant**. The first connection used the grant.

The receiving app must stop direct input before covering its controls with another view inside the same window. Tactile can detect a separate overlapping window but cannot inspect the app’s internal view stacking.

For a transport failure, check that the grant is still open. If both apps accepted each other's identity but registration ended as `.invalid`, check that the entire receiving window is on the display paired with the selected touchscreen. Move it there before granting a new session. For an identity failure, verify that both apps are the intended signed builds. Granting the receiver Accessibility or Input Monitoring is unnecessary.

In Console, filter by subsystem `TactileDirect` and category `connection`. Check the last stage on each side.

1. The sample reports startup, window visibility, key-window changes and the first drawing of the manual button. Guided setup records the setup action, continuation and interactive request separately. Tactile records prompt presentation and, if still pending after a second, visibility and focus. A mouse down alone does not confirm that the action ran.
2. Tactile records the **Choose an app…** action, whether the panel was ready, and whether the chooser returned a selection or was cancelled. A selection still needs to pass the signed-app check before the listener opens.
3. The sample records the manual grant action and validates its control surface. The client connects and the service accepts. Both sides check the kernel identity and signing requirement. A refusal records the failing stage and, where available, a numeric system error.
4. The client sends its registration. Only after the service accepts the window and mapping do both sides report an open session. Closing the listener after authentication is normal. The service logs milliseconds from the registration request to ready or refusal. This interval excludes the chooser and initial authentication and does not measure touch latency.

When a window blocks registration, Tactile reports the first obstruction in Settings. Its local log includes the kind of window, the owning process number and its rectangle in desktop points when available. The receiver only gets `.covered`. The log omits application names, window titles, contact data and audit tokens. A synthetic exchange between signed processes checks the transport and framing. It cannot verify physical touch routing.

## Integrating

Add the local Swift package in `Packages/TactileKit` and link only the `TactileDirect` product. Use a retained, main-actor `DirectClient` per receiving window. Bind it to a visible, unclipped, axis-aligned AppKit view. A native host embedding a web view must keep authentication and connection management on the native side.

```swift
import AppKit
import TactileDirect

@MainActor
final class SurfaceInput {
    private var owners: [UInt64: Int] = [:]
    var update: (Int, CGFloat) -> Void = { _, _ in }
    var hitTest: (CGPoint) -> Int? = { _ in nil }

    private lazy var client: DirectClient = DirectClient(
        onBatch: { [weak self] batch in self?.apply(batch) },
        onStatus: { [weak self] status in
            if case .ended = status { self?.owners.removeAll() }
        })

    func enable(in view: NSView) throws { try client.requestAccess(in: view) }
    func resume(in view: NSView) throws { try client.resumeIfAllowed(in: view) }
    func connectManually(in view: NSView) throws { try client.start(in: view) }
    func disable() { client.stop() }

    private func apply(_ batch: DirectBatch) {
        for event in batch.events {
            let id = event.point.id
            switch event.phase {
            case .lift, .cancel:
                owners[id] = nil
            case .down, .move:
                guard let p = client.position(inView: event.point) else { continue }
                if event.phase == .down, let control = hitTest(p),
                   !owners.values.contains(control) {
                    owners[id] = control
                }
                if let control = owners[id] { update(control, 1 - p.y) }
            }
        }
    }
}
```

* All three connection methods can throw before a connection exists. Wait for `.ready(source)` before processing contacts. `.cancel` ends a contact, while `.ended(reason)` ends the registration. On a terminal end, invalidate queued UI work and clear captures. Call `stop()` before replacing controls or discarding the client.
* Each batch is atomic. `source.session` identifies this registration and mapping. `source.touchscreen` is an opaque panel token scoped to this grant, never a serial number. `source.display` is the current Core Graphics display ID. Key asynchronous work by session and contact ID. Retire the entire session on disconnect.
* `point.id` lasts from down to lift or cancellation. A hardware ID can be reused. A new lifetime always gets a new ID. Never derive identity from array order, nearest position or slider index.
* `point.position` is calibrated, oriented and normalized to the paired display, top-left origin, in 0…1. `position(inView:)` converts it to the registered view's normalized space. Multiply by logical view size once. Invert y only for a bottom-left coordinate system. Never use a visually compensated circle position as input.
* `batch.time` is the first report's host uptime in seconds, even when a scan spans several reports. The reader uses callback time if the HID timestamp is missing or more than one second in the future. Local cancellation uses the time the loss was detected. Compare with `ProcessInfo.processInfo.systemUptime` on this Mac.
* Each batch emits lifts first, then the current contacts. Their order can change from one scan to the next. Moves include stationary contacts. A lift or cancel reports the last accepted position. A cancel must release captures without firing a release action.
* Capture on down only. A miss or a second finger on an occupied track cannot acquire it later in that lifetime. Controls must process lifecycle events even when painting is throttled. Do not synthesize mouse events or install a global mouse filter. Keep ordinary single-pointer input available outside a direct group.

## Routing and cancellation

Tactile keeps the existing device reader, calibration, mapping, confidence, edge, palm and finger-limit rules. `TouchPipeline` offers the complete accepted set after filtering and before the pointer arbiter. The gesture engine, pointer keeper, output sender, circle prediction and frame recorder do not receive direct groups. Per-contact debug logging is skipped. There is no two-finger cap. If the panel reports neither width nor confidence, the corresponding palm checks cannot distinguish a palm. The existing whole-hand rule can reject five near-simultaneous landings.

The first report containing an accepted finger chooses the route. A resting palm alone does not choose it. A fresh tap or gesture outside the controls goes through ordinary macOS routing, including clicks on Stop and on windows above the controls. The button stays in place until the click arrives. If a direct group loses eligibility mid-drag, all its contacts are cancelled and the group stays consumed until a real empty report. Other panels and physical pointing devices keep their routes.

One channel belongs to one verified window. Several approved windows can remain registered on the same display. At each new group Tactile checks active windows and delivers only to a single eligible destination. A focus change or obstruction interrupts a group without ending registration. Permissions, device or mapping loss, Stop, window closure and transport failure end the affected registration. A lost lift can require a further touch and lift to clear the panel.

Direct Sliders remembers the display UUID locally after `.ready` and uses its current visible frame to position the next window. A missing, ambiguous or too-small display falls back to normal window placement. Window position conveys no authorization. Always recheck the surface and approval on launch.

## Local connection

Both peers must be Developer ID signed. The client pins the official Tactile identity. Tactile validates the selected bundle, then pins its signing identifier and team. Both ends validate the connected process using the kernel audit token, effective user, audit session and Security framework code requirement. A client-supplied PID or bundle name conveys no authority. The server verifies the foreground PID, display, window number, layer, rectangle and unobstructed surface. Menus, sibling windows and other overlapping windows block direct delivery. Exclude system edges from the view. No blanket exception is made for window levels.

Tactile ignores two display-only objects during the window check. One is its own hidden, click-through touch indicator on the paired screen, matched by process, retained window number and indicator level. The other is the macOS cursor, matched by the system WindowServer executable and the cursor level. If identification fails, the overlap still blocks input. No app can register exceptions.

After a tap brings a window forward, the next fresh drag can reach an eligible control during the desktop double-click interval. Only a successful direct selection ends that interval early. Ordinary double-clicks elsewhere still work. A held finger cannot turn into a new drag by switching apps.

Version 1 uses a user-private directory under the per-user temporary directory and a mode 0600 Unix stream socket. It supports unsandboxed, same-login apps sharing that directory. Sandboxed apps require a separately designed rendezvous. There is no TCP endpoint, app-group entitlement, shared password or unsigned fallback. The supported API is the Swift product. Other languages should bind a native adapter built against that product.

The stream uses a four-byte big-endian size followed by at most 65,536 bytes of UTF-8 Codable JSON, version 1. The receiver requests a window and surface, then waits for a new session. Frames carry a strictly consecutive sequence beginning at 1, an immutable source, monotonic timestamp and the full set of points, including the empty set. Duplicate IDs, retired IDs, sequence gaps, stale sessions and malformed coordinates invalidate the stream. Reads are bounded and non-blocking. A short write ends the connection instead of buffering stale movements. Heartbeats run every 100 ms during setup and while available. The peer timeout is 2 s during guided setup, 3 s while unavailable or awaiting a fresh return pulse, and 300 ms for live input. The maximum frame age is 100 ms. The pipeline separately limits device silence to 1.5 s. These thresholds need attended validation. Transport loss triggers local cancellation even if a final message never reaches the peer.

A silent setup can enter `.waitingForPanel` for exactly one remembered app, build, panel and display. Both sides stop their heartbeat timers. Tactile releases the setup slot and its activity assertion. The stream can only end. When the matching input source becomes usable, Tactile rechecks the saved approval and sends `.end(.panelReady)` to wake the client. The client discards that stream and checks the window again on a new authenticated connection. No frames, prompts or grants can travel over a waiting stream. Stop, Forget, focus loss and closure cancel the wait. **Stop direct touches** remains available in Settings while the panel is unplugged and preserves the remembered approval.

The SDK sends `.availability(false)` on resignation and `.availability(true)` on return. Tactile echoes these messages in stream order. Until the last echo, in-flight frames advance the receiver’s sequence without starting or moving controls. `.interrupted(reason)` cancels active contacts while preserving the registration. A positive availability message never overrides the service’s own foreground, window, display, identity or permission checks.

When a peer sends a complete `.end` message, it stops reading, cancels its timer and ends the session immediately. It keeps only the socket open for one heartbeat deadline so the receiver can verify the kernel peer identity on the final read. This is two seconds during setup, three seconds while unavailable or awaiting a fresh pulse, and 300 ms during live input. A failed send or an end received from the other peer needs no delay. Never infer a specific refusal from a transport failure.

Version 1 maps unknown end reasons to `.invalid`, but an unknown message type ends the connection. After release, introduce new message types only with a new envelope version or after both peers have confirmed support.

When a window gives up focus, each peer slows to one heartbeat per second on receipt of the withdrawal or its echo. No frames may follow an acknowledged withdrawal. A foreground notification sends an immediate, timestamped return. Each transition must arrive within the receiving peer’s current deadline. While unavailable or waiting for the first fresh pulse, that deadline is three seconds and delivery is disabled.

On return both peers restart the 100 ms timer and send an immediate heartbeat. The client withholds its pulse until the last return echo arrives. Tactile waits for a new client pulse and sends a fresh pulse ahead of the first frame. Queued pulses from before the transition and pulses over 300 ms old cannot open delivery or extend this wait. The 300 ms live deadline and 100 ms frame age limit apply to every drag.

While a grant is waiting for its receiver or a session is open, Tactile requests timely background execution even when the last finger has lifted. The SDK also holds an activity for the registered window. These activities allow system sleep but may limit App Nap even when the window is unavailable. They end on grant expiry or session termination. Closing Settings leaves an active grant intact. Receivers must still handle a timeout and clear every captured control.

## Reference and remaining validation

`Tools/direct-sliders` is the standalone AppKit entry point. Its four tracks use `DirectSliderDemo` and only change local values. The package includes an app bundle metadata template. Compile the target without launching it:

```sh
swift build --package-path Tools/direct-sliders --target DirectSliders
```

For a future attended trial, package the executable as `Contents/MacOS/DirectSliders` with a distinct signing identifier. Copy `Tools/direct-sliders/Info.plist` to `Contents/Info.plist`. The executable alone cannot satisfy the signed-app admission check. Use an approved pair of signed applications on a supervised bench. Verify mutual authentication and denial of a different identity, first contact, 50 crossings alternating lift order, a third and fourth control, stationary touches, overlays, focus, sleep, cable loss, permission loss, crash recovery and the next ordinary tap. Check switching between two signed receivers, kill one mid-drag and confirm no capture or click survives. Compare idle wakeups and energy with zero, one and two registered windows, both foreground and background. Check for duplicate OS input with a real mouse, trackpad and second panel. Measure report-to-receive and receive-to-paint separately, including tail latency and cancellation counts. Do not log touch coordinates or use live equipment.
