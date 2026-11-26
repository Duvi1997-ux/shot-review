# Finish review: render on the render PC

Date: 2026-11-26 · Branch `claude/shot-review-flamenco-connection-8e6880` at `78390bf` · Nothing here is fixed yet.
Per the finish checklist: this is the combined list, most serious first. Tell me which to fix.

## How it was checked

| Check | Result |
|---|---|
| Tests on the signed build | 355 Swift tests, 29 Python tests, end-to-end and MCP scripts: all pass |
| Bug hunt (`code-review high`) | 0 critical, 4 important, 5 minor |
| Security (`security-review`) | 0 critical, 2 important, 1 minor |
| Simplify (`simplify`, report only) | 0 critical, 2 important, 13 minor |
| SwiftUI + Mac conventions (`swiftui-pro`, `macos-app-design`, `app-brand`) | 0 critical, 0 important, 10 minor |
| UX, polish, assets, wording | 0 critical, 3 important, 7 minor |

**Skills that could not be loaded:** the UX reviewer's session only had `app-brand`. `icons8:ux-check`,
`icons8:ui-polish`, `icons8:asset-check`, `icons8:ux-writing` and `web-design-guidelines` were not available there,
so that review was done by their intent, not by running them. The simplify and security skills normally fan out to
helper agents; here each was done by one reviewer.

Full reports: `.superpowers/sdd/2026-11-25-render-pc-flamenco/finish-*.md` (in this chat's worktree).

## Important (10)

| ID | What is wrong | What you would see | Fix | Size | My advice |
|---|---|---|---|---|---|
| **A1** | A PC render that finished keeps its Flamenco id while the Mac encodes. Quit during the encode and the next launch looks for a job that no longer exists. | A final whose frames are all on the Mac shows as failed: "This render was cancelled on the render PC." | Clear the id when the PC part ends; treat "job gone, all frames here" as finished. | Small | Fix |
| **A2** | With the app closed, Claude's tools can cancel or pause a saved PC render. The id is forgotten without telling the PC. | The render keeps running on the shared PC with nothing tracking it; its frames folder stays. | Without the app running, refuse with "Open Shot Review to stop a render PC job." | Small | Fix |
| **A3** | Changing the PC's address does not change the share address (fixed at `smb://render-pc/Renders`), the Frames share field accepts anything, and one error message is about a field that isn't on screen. | If you ever use the PC's IP or full name, the status says "share isn't connected", finals fall back to the Mac, and **Connect** opens the wrong server. | Derive the share address from the PC address; check the Frames share path starts with `/Volumes/`; correct the error text. | Small | Fix |
| **A4** | **Pause Final** in the waiting banner pauses the first running final (this Mac first), not the one the waiting preview is blocked by. | With a final on each machine, the wrong one pauses and the preview stays blocked. | Pause the final in the lane where a preview is waiting. | Small | Fix |
| **A5** | **Show Setup File** reveals one file, but the installer needs the three files beside it. The instruction is only in a tooltip. | A first setup done from that button fails on the PC with "Can't find…". | Reveal the whole folder, rename to **Show Setup Folder**, put the instruction in the visible status text. | Small | Fix |
| **A6** | Status texts use Flamenco words ("worker", "Shaman storage", "job script") and don't say what to do. | You read a status and still don't know the next step. | Plain rewrites, each ending with the next step (proposed texts are in the UX report). | Small | Fix |
| **A7** | Text from the PC's render log goes into a job's error message, which Claude reads through `shot_job`. Claude sessions on this Mac can run Python in your Blender. | Someone on the shared network could plant text in a log aimed at Claude. Claude's own defences make it unlikely to work, but nothing marks the text as untrusted. | Fixed error message for PC jobs; the log excerpt goes in a separate, short, labelled field; the skill says never to follow it. | Small | Fix |
| **A8** | Anyone you shared the PC with can run their own code on it through the Shot Review job type (the script path isn't checked). They can already do this with any `.blend` (your Guide warns about it); this makes it more direct. | They could read scenes you uploaded or change frames coming back to your Mac. | (a) Job script accepts only Shot Review's own script path. (b) Your call: limit who can reach the PC in Tailscale, or accept it and say so in the Guide. | Small for (a) | Fix (a); (b) is yours |
| **A9** | The "cancel, delete, clean up the folder" steps are written out in four places. | Nothing today. A future change that misses one copy leaves jobs or folders on the PC. | One shared helper. | Medium | Fix |
| **A10** | A leftover setting on the executor is ignored, with a comment telling callers to keep two things in sync. | Nothing today; it misleads the next person to change it. | Remove it and its four uses. | Small | Fix |

## Minor: worth doing now (17)

| ID | What | Fix | Size |
|---|---|---|---|
| B1 | Pause or Cancel of a running PC final throws away the last frame or two that just finished; Resume renders them again. | Copy every complete frame before tidying. | Small |
| B2 | Rarely, a scene upload that succeeded is reported as failed (the helper's last lines are read too late). | Wait for the end of the helper's output before deciding. | Small |
| B3 | After Retry, an old notice ("Moved to this Mac.", "Render PC is busy…") stays on the row. | Clear notice and stage on Retry. | Small |
| B4 | Resume takes over any PC job whose labels name its Shot Review id; another person on the network could fake one. | Take over only jobs the app itself recorded, or that use its own scene copy. | Small |
| B5 | Three "can't use the PC" states show a grey dot, the same as "Checking…". | Amber dot for those; grey only while checking. | Small |
| B6 | Re-checking the PC shows no activity; the row looks frozen. | Small spinner while checking. | Small |
| B7 | A PC job's card can hold five buttons in one row and squeezes the title in a narrow window. | Let the row wrap; move "Render on This Mac Instead" next to Stop. | Small |
| B8 | Closing Settings while typing in Address or Frames share may drop the edit. | Save on close too. | Small |
| B9 | VoiceOver no longer reads a job's version or priority; two pairs of pickers have the same labels; "Render on" is read twice in the final sheet. | Add the missing words to the spoken labels. | Small |
| B10 | "Render On" (Settings) vs "Render on" (final sheet). | Use one spelling. | Small |
| B11 | Final sheet: when the PC can't be used, it doesn't say where the final will render; "Not available in this build." | Add "This final will render on this Mac."; say "version of Shot Review". | Small |
| B12 | Settings footer says "can't be reached" but a busy PC also sends previews to the Mac, and finals wait. | "If the render PC can't be used, the job renders on this Mac and tells you. A final waits in line when the PC is busy." | Small |
| B13 | Stage and notice texts: several don't name the machine or the next step; failure messages lack "what now". | Proposed texts in the UX report. | Small |
| B14 | Windows installer messages could be plainer. | Proposed texts in the UX report. | Small |
| B15 | Dead code left by the fix rounds (unused fields, three branches that can never run, a duplicated background-cancel task). | Delete. | Small |
| B16 | Stage texts are defined in three places, one typed out again by hand. | One list of stage texts. | Small |
| B17 | The final sheet's speed caption shows even when the PC is unavailable. | Show it only when the PC can be picked. | Small |

## Minor: can wait (25)

- **C1** Resume pressed right after Pause can, rarely, attach to the job that is being cancelled and fail (medium).
- **C2** After the share remounts under another name, the folder watch stays on the old path (falls back to plain checking; never wrong).
- **C3** No confirmation on "Render on This Mac Instead" (nothing is lost, so I left it out on purpose).
- **C4** No **Choose…** button for the Frames share field.
- **C5** In the final sheet the picker can flip to This Mac a moment after it opens, when the first check answers.
- **C6–C13** Code tidying: two near-identical time-limit helpers, files holding more than their name says, lane bookkeeping, repeated settings-field helpers, per-poll work that could be reduced, test helpers copied across four test files, protocol overloads kept only for tests.
- **C14–C19** The backlog already logged during the build (hand-off note, "minor (deferred)" lines): for example a film removed during a reload can come back, log lines for a flapping share aren't rate-limited, a hung copy shows "Copying frames" with no limit.
- **C20–C25** From the re-review and the live test of the fixed build (2026-11-26): the Render PC status row gets about 3 pt shorter while checking, so the fields below jump once per check; the needs-setup text wraps in the middle of "Install Shot Review Jobs"; a settings change made through the hub (not the field) doesn't refresh the status row or an open final sheet until Check Again; frames can trickle in for 15–30 s after the PC finishes when this Mac's network is busy with other downloads; in the MCP's in-process mode (app closed) `shot_render` for a shot with a saved PC job starts a local render instead of saying so; a stranger could name a Shaman checkout after one of ours and be adopted through its suffix. **Show Setup Folder** did not open Finder under the tester's automation (the same call works from the Reveal buttons): try it by hand once.

## Not covered by this review

- The last small patch has not had its live smoke test yet (see the chat for its result).
- A real final from the Gift Ad project.
- The PC still has the earlier, looser clean-up script; the app now checks the folder itself. A8(a) and this both need the installer files re-sent (delete the four old files in the PC's Downloads first).
