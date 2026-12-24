# Retro log

One entry for each feature, as the ways-of-working skill describes. Run `/process-retro` at 5 unconsolidated entries.

## 2026-12-24 HomeToucher 4: engine, SwiftUI, sound, homes, one panel size (T2)
- catches: gate round 1 = 12 findings (9 fixed, 3 declined) and 7 test gaps; round 2 = 2 (S1); user = 1 (a server that answers from its other address)
- DG/IG: not scored; round 1 was not recorded with weights
- friction: review worktrees needed a hook-safe way to write files (scripts through the Write tool)
- tier-call: right
- delegation: depth reader, mutation finder (sonnet), confirming reader (sonnet, medium): all three findings sets held when checked against the code
- unconsolidated: 1
- improve: for every wait on the network, write down at design time what ends it. Three findings (stalled message, lost release, sound queue) were about how something ends, not how it works

## 2026-12-25 Screen list, the app's side (T2)
- catches: design gate = 10 findings, most of them for the Store's part, before any of it was built; mutation = 1 test gap; gate round 1 = 8 (3 S2, 5 S1; one named a test that existed); round 2 = 2 (S1); user = 1 (use the existing API call instead of new message types)
- DG/IG: not scored
- friction: attaching the debugger while the app connects makes the connection fail; wait for the picture first
- tier-call: right
- delegation: design gate and depth reader (fable, high), mutation finder and confirming reader (sonnet, medium). Every finding was checked against the code; one part of one finding was wrong
- unconsolidated: 2
- improve: for every notice or value given to the system, write down at design time who else may be in focus and in which language it is spoken. Two of the three S2 findings of round 1 were about what iOS does with a correct value
