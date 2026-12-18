# PR 5 test record

- PR: 5 (`bintis/zui`), branch `lane/ag-covers`, worktree `/home/bintis/Code/ryn-lanes/ag-covers/zui`, head `26f16a64`, base `origin/main` `19f9b37a`. Title: `canvas: keep pooled layer paint, smear, composite, and limit size-invariant`.
- Defect fixed: `r_route_consistency` R1 genres revisit tile diff at `(3008, 1536)` caused by pooled `.blur = 24` layer backing-size dependence in `src/canvas.zig`.
- Changes: `src/canvas.zig` (`+55` net first-party lines, `0` net functions).
- Unit and build checks: `zig build check` PASS (`0` files >2000 lines, `0` Zig lines >100 cp, `+55` net lines, `0` net functions); `zig build test` PASS; `coupling-guard.py` PASS.
- Black-box test program: not changed. No timed ledger round.
- Main baseline round: `rst4-merged-1214-1223` (`/home/bintis/.local/state/ryn-test-keep/rst4-merged-1214-1223/result.txt`), `Ryn ed024cb0` equivalent. Summary: `FAIL pages_opened=16 max_opens_per_page=1 passed=29 failed=10` (`library_scan` `SKIP`).
- Branch round: `ag1-merged-1214-1432` (`/home/bintis/.local/state/ryn-test-keep/ag1-merged-1214-1432/result.txt`), 5 shards, real Pi library, 303 s. Combined `lane/ag-combo`: `Ryn 9fd39904` (containing `lane/ag-covers 885deae7`, `lane/ag-mem 01edb353`, `lane/ag-ui-frame baf42c17`), `zui-kit a7763cf`, `zui 68b1f729` (containing `lane/ag-covers 26f16a64`, `lane/ag-ui-frame bd0d23b9`). Summary: `FAIL pages_opened=16 max_opens_per_page=1 passed=33 failed=6` (`library_scan` `SKIP`).
- `r_route_consistency`: `rst4-merged-1214-1223` FAIL `4 passed, 1 failed (tail: R1: genres from playlists pixel tile differs at 3008,1536 64x64)`; `ag1-merged-1214-1432` PASS `5 checks passed (tail: R1-R4: 5 revisit checks consistent, 0 log warnings/errors)`.
- Other improved cases in `ag1-merged-1214-1432`: `b_controls_crawl` (`FAIL 9 passed, 1 failed` -> `PASS 10 checks passed`), `v9_gold_lines` (`FAIL 0 passed, 1 failed` -> `PASS 1 checks passed`), `scroll_thumb_place` (`FAIL 31 passed, 1 failed` -> `PASS 32 checks passed`).
- Review and approval facts: `dup-finder` pre-PR audit running; human permission not needed (no test-program or budget changes).

| item | main | branch | verdict |
|---|---|---|---|
| Tool check | r_route_consistency: FAIL (rst4-merged-1214-1223: 4 passed, 1 failed; tail: R1: genres from playlists pixel tile differs at 3008,1536 64x64) | r_route_consistency: PASS (ag1-merged-1214-1432: 5 checks passed) | better |
| LIBRARY | PASS | PASS | equal |
| f_open_budget | FAIL (6 passed, 10 failed) | FAIL (7 passed, 9 failed) | equal |
| v_open_stability | PASS | PASS | equal |
| blank_content | PASS | PASS | equal |
| nav_sync | PASS | PASS | equal |
| v6_idle_covers | PASS | PASS | equal |
| v7_icon_size | PASS | PASS | equal |
| v8_idle_lyrics | PASS | PASS | equal |
| detail_head_row | PASS | PASS | equal |
| q_queue_button | PASS | PASS | equal |
| locale_text | PASS | PASS | equal |
| d25_idle | PASS | PASS | equal |
| g_scroll_budget | FAIL (0 passed, 2 failed) | FAIL (0 passed, 2 failed) | equal |
| l_virtual_list | PASS | PASS | equal |
| p_locate | PASS | PASS | equal |
| hover_clean | PASS | PASS | equal |
| h_table_header | PASS | PASS | equal |
| q_queue_hud | PASS | PASS | equal |
| b_controls_crawl | FAIL (9 passed, 1 failed) | PASS (10 checks passed) | better |
| v9_gold_lines | FAIL (0 passed, 1 failed) | PASS (1 checks passed) | better |
| r_route_consistency | FAIL (4 passed, 1 failed) | PASS (5 checks passed) | better |
| k_shortcuts | PASS | PASS | equal |
| a_audio_e2e | PASS | PASS | equal |
| w_window_lifecycle | PASS | PASS | equal |
| library_scan | SKIP | SKIP | equal |
| m_resource_budget | FAIL (0 passed, 5 failed) | FAIL (0 passed, 5 failed) | equal |
| rh_chrome_layout | PASS | PASS | equal |
| now_playing_stage | PASS | PASS | equal |
| home_three_tier | PASS | PASS | equal |
| favorites_folders_kana | PASS | PASS | equal |
| files_drawers | PASS | PASS | equal |
| settings_subpages | PASS | PASS | equal |
| rest_layout | PASS | PASS | equal |
| scroll_thumb_place | FAIL (31 passed, 1 failed) | PASS (32 checks passed) | better |
| glass_see_through | PASS | PASS | equal |
| applet_popup | PASS | PASS | equal |
| g_scroll_storm | FAIL (0 passed, 8 failed) | FAIL (0 passed, 8 failed) | equal |
| g_grid_min_4k | FAIL (1 passed, 7 failed) | FAIL (1 passed, 7 failed) | equal |
| g_drag_storm | FAIL (0 passed, 16 failed) | FAIL (2 passed, 14 failed) | equal |
| settings_aligned | PASS | PASS | equal |
| aligned_library_pages | PASS | PASS | equal |
| SUMMARY | FAIL (pages_opened=16 max_opens_per_page=1 passed=29 failed=10) | FAIL (pages_opened=16 max_opens_per_page=1 passed=33 failed=6) | equal |

Main is `rst4-merged-1214-1223` (1 round). Branch is `ag1-merged-1214-1432` (1 round).

## Worse items
- None.

## Open
- Missing data: none. All 40 cases, `LIBRARY`, and `SUMMARY` have a verdict in `rst4-merged-1214-1223` and `ag1-merged-1214-1432`.
- Remaining FAIL rows in `ag1-merged-1214-1432` (`f_open_budget`, `g_scroll_budget`, `m_resource_budget`, `g_scroll_storm`, `g_grid_min_4k`, `g_drag_storm`) also FAIL in `rst4-merged-1214-1223`.
- 未测 (not tested): `library_scan` (`SKIP` in both rounds: no writable local music root available); `a_audio_e2e` `88200 Hz` rate leg (the library has no FLAC track of this rate); unit tests of the Ryn acceptance test tool; timed ledger round (no test-program changes).
