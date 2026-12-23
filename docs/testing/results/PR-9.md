# PR 9 test record

- PR: 9 (`bintis/zui`), branch `lane/user-1219`, worktree `/home/bintis/Code/ryn-lanes/user-1219/zui`, head `778150d`, base `417078e8`.
- Product change: `src/scene.zig` lets a node record that it shifted. Only shifted nodes refresh the scene. A subtree motion keeps the layer key of a layer outside it.
- Product change: `src/scene.zig` lets equal clip groups in a row share one node. `src/textures.zig` keeps a picture seen in the last builds through arrange and trim, and a wrapped build number never brings an old picture back.
- Product change: `src/fade_test.zig` adds tests for the ease key, the subtree motion and the wrapped build number.
- Round source: Ryn `ba5b9775f`, zui-kit `f4482a9`, zui `778150d`. Marked by the branch `mark/v8by`.
- Test program change: hover check at 4120 us and press wait of at most 12.5 ms. The recorder shows the newest frame in the route pictures. FAIL texts print frames, commits and areas.
- Test program approval: user 2026-12-23 "允许，并单独检查悬停 (推荐)" and "等待 12.5 ms (推荐)". Approval hashes: 3a508cd4b1642485c8ab18c4e7dc93d6b0a078e187834aed6181a8983145090e, 449d45c6bd53574b142b08761ea0287120fb70479c858d07c8c01fe6680d2ead, 8e05a0929bb4d0fccbd28058c97ab12395f61dc322cb6467290b76d298344453.
- Test program permission: user 2026-12-23 "只要不放松的修改测试不需要问我" (changes that loosen nothing need no question).
- Test session change: `tools/supervisor/hyprland-screencopy-no-frame.patch`. The 9 ms capture timer starts again at each request. User permission 2026-12-22 "允许". Round v8by ran with it. Round v8ba did not.
- Merge approval: user rule of 2026-12-22, verbatim: "任何字数增长的，需要合入的时候 经过 代码复用审查，和必要性审查，通过后视作我许可".
- Code reuse review: FAIL with four required changes, all made.
- Necessity review: FAIL with three required changes, all made. Its second answer says that the growth is then a PASS.

## Line growth and check

- Check v8ca of this head: rc=0.
- First-party lines: 224197 -> 224964 (+767). First-party functions: 10594 -> 10626 (+32).
- Lines over 100 columns: 0. Files over 2000 lines: 0.
- Changes after round v8by, not in a black-box round: zui-kit `f4482a9` -> `738ff76` (a pointer motion steps a running fade at once; a panel reports its presentation only in a trace). Ryn `ba5b9775f` -> `3daa1b702` (one glibc heap counter, one settings write path, no heap count per owner, no special hold for a clear button).

## Rounds

- Main baseline `v8ba` (Ryn `a5d80ff9`, zui-kit `c536f0fb`, zui `417078e8`): `~/.local/state/ryn-test-keep/v8ba-merged-1223-0344/result.txt`. SUMMARY: passed=24 failed=15.
- Proof round `v8by` (Ryn `ba5b9775f`, zui-kit `f4482a9`, zui `778150d`): `~/.local/state/ryn-test-keep/v8by-merged-1223-1559/result.txt`. Shards `v8by.1-1223-1555` to `v8by.5-1223-1555`. SUMMARY: passed=26 failed=12.
- Round time: 877 s (tests 251 s; the rest is a build with a cold cache). This is above the 600 s limit for a timed round.
- FAIL to PASS: rh_chrome_layout, applet_popup, aligned_library_pages. PASS to FAIL: none. One PASS became SKIP: v8_idle_lyrics.
- Verdict: improved ("ratchet") for lane/user-1219, lane/bb-slot, lane/bb-open, lane/sc-1222. "pass" for lane/hd-1222 (m_resource_budget, applet_popup).
- Visible trade-off: on a display of more than 125 Hz a fade steps at 60 Hz, so that the next input finds a free display slot.
- 12 cases still fail. Each of them also fails on main.

## Results

| check | main | branch | verdict |
|---|---|---|---|
| Tool check | FAIL: rh_chrome_layout (12 passed, 3 failed); FAIL: applet_popup (0 passed, 1 failed); FAIL: aligned_library_pages (1 passed, 1 failed) | PASS: rh_chrome_layout (15 checks passed); PASS: applet_popup (1 checks passed); PASS: aligned_library_pages (2 checks passed) | better |
| f_open_budget | FAIL (12 passed, 4 failed) | FAIL (15 passed, 2 failed) | better |
| v_open_stability | PASS (15 checks passed) | PASS (15 checks passed) | equal |
| blank_content | FAIL (9 passed, 7 failed) | FAIL (13 passed, 3 failed) | better |
| nav_sync | PASS (10 checks passed) | PASS (10 checks passed) | equal |
| v6_idle_covers | PASS (5 checks passed) | PASS (5 checks passed) | equal |
| v7_icon_size | PASS (3 checks passed) | PASS (3 checks passed) | equal |
| v8_idle_lyrics | PASS (2 checks passed) | SKIP | worse |
| detail_head_row | PASS (4 checks passed) | PASS (4 checks passed) | equal |
| q_queue_button | PASS (16 checks passed) | PASS (16 checks passed) | equal |
| locale_text | PASS (16 checks passed) | PASS (16 checks passed) | equal |
| d25_idle | PASS (10 checks passed) | PASS (10 checks passed) | equal |
| g_scroll_budget | FAIL (0 passed, 2 failed) | FAIL (1 passed, 1 failed) | better |
| l_virtual_list | PASS (14 checks passed) | PASS (14 checks passed) | equal |
| p_locate | PASS (7 checks passed) | PASS (7 checks passed) | equal |
| hover_clean | PASS (10 checks passed) | PASS (10 checks passed) | equal |
| h_table_header | PASS (7 checks passed) | PASS (7 checks passed) | equal |
| q_queue_hud | PASS (1 checks passed) | PASS (1 checks passed) | equal |
| b_controls_crawl | FAIL (8 passed, 2 failed) | FAIL (8 passed, 2 failed) | equal |
| v9_gold_lines | PASS (1 checks passed) | PASS (1 checks passed) | equal |
| r_route_consistency | FAIL (0 passed, 5 failed) | FAIL (1 passed, 4 failed) | better |
| k_shortcuts | PASS (1 checks passed) | PASS (1 checks passed) | equal |
| a_audio_e2e | FAIL (0 passed, 1 failed) | FAIL (0 passed, 2 failed) | worse |
| w_window_lifecycle | PASS (1 checks passed) | PASS (1 checks passed) | equal |
| library_scan | SKIP | SKIP | equal |
| m_resource_budget | PASS (5 checks passed) | PASS (5 checks passed) | equal |
| rh_chrome_layout | FAIL (12 passed, 3 failed) | PASS (15 checks passed) | better |
| now_playing_stage | PASS (2 checks passed) | PASS (2 checks passed) | equal |
| home_three_tier | PASS (2 checks passed) | PASS (2 checks passed) | equal |
| favorites_folders_kana | PASS (9 checks passed) | PASS (9 checks passed) | equal |
| files_drawers | PASS (13 checks passed) | PASS (13 checks passed) | equal |
| settings_subpages | FAIL (0 passed, 1 failed) | FAIL (0 passed, 1 failed) | equal |
| rest_layout | PASS (16 checks passed) | PASS (16 checks passed) | equal |
| scroll_thumb_place | FAIL (31 passed, 1 failed) | FAIL (32 passed, 1 failed) | equal |
| glass_see_through | PASS (1 checks passed) | PASS (1 checks passed) | equal |
| applet_popup | FAIL (0 passed, 1 failed) | PASS (1 checks passed) | better |
| g_scroll_storm | FAIL (0 passed, 8 failed) | FAIL (0 passed, 10 failed) | worse |
| g_grid_min_4k | FAIL (1 passed, 7 failed) | FAIL (2 passed, 7 failed) | equal |
| g_drag_storm | FAIL (4 passed, 12 failed) | FAIL (5 passed, 13 failed) | worse |
| settings_aligned | FAIL (0 passed, 1 failed) | FAIL (0 passed, 1 failed) | equal |
| aligned_library_pages | FAIL (1 passed, 1 failed) | PASS (2 checks passed) | better |
| SUMMARY | FAIL (passed=24 failed=15) | FAIL (passed=26 failed=12) | better |

## Worse items

- v8_idle_lyrics: worse
- a_audio_e2e: worse
- g_scroll_storm: worse
- g_drag_storm: worse

## Memory

- Memory limit of the user since 2026-12-22: core-ui 32 MB alone, the other endpoint processes together 16 MB.
- core-ui normal peak in v8by: 30060544 B (limit 32000000 B). In v8ba: 31260672 B.
- m_resource_budget: PASS on main and on the branch (5 checks passed each).

## Notes

- v8_idle_lyrics: branch SKIP. The log says: skipped without found-lyrics track.
- Defect text: not given. The Tool check row uses the three FAIL to PASS checks.
- Not in `main-defects.tsv`: all worse items above.
