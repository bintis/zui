# PR 4 test record
- PR: 4 (bintis/zui), branch `lane/fl-thumb`, worktree `/home/bintis/Code/ryn-lanes/fl-thumb/zui`, head `e4701a1` (zui), base `1310a79` (merge of PR 3).
- Defect: not given. The target case is Ryn black-box `scroll_thumb_place` (AZ first frame and rail press frames over 4120 us).
- Changes: not given.
- Review: not given.
- Merge approval: not given.
- Black-box round `thm4-merged-1214-0314` (5 shards, real Pi library, 291 s): Ryn `lane/fl-thumb` 79ded34c on main 6191d784; zui-kit 1546988, efcd7de, 6be3337, 87ef409; zui e4701a1. SUMMARY: pages_opened=16 max_opens_per_page=1 passed=29 failed=10.
- Main baseline: `base3-merged-1214-0226` (Ryn main 6191d784). SUMMARY: passed=28 failed=11. Extra no-lane rounds: `fol1-merged-1214-0248` (passed=31 failed=8), `gld5-merged-1214-0258`, `mem3-merged-1214-0232`.
- Earlier rounds of this lane (scroll_thumb_place FAIL in all three): thm1-merged-1213-2210 (29 passed, 3 failed; albums AZ first frame 6348 us), thm2-merged-1213-2341 (29 passed, 3 failed; albums AZ rail press frames cpu=5159us), thm3-merged-1214-0135 (29 passed, 3 failed; albums AZ first frame 5232 us).
- Timed ledger round: not run. The test program does not change.
- Unit tests: 未测.

| Tool check | defect fixed | main | branch | verdict |
|---|---|---|---|---|
| scroll_thumb_place | AZ first frame and rail press frames over 4120 us | FAIL (base3: 29 passed, 3 failed; albums 6553 us, artists 80482 us, composers 12237 us; fol1 FAIL 31 passed, 1 failed, artists 4666 us; gld5 FAIL 29 passed, 3 failed; mem3 FAIL 31 passed, 1 failed, artists 18355 us) | PASS (32 checks passed; thumb 3 px inside the right edge and clear of other controls) | better |

| item | main | branch | verdict |
|---|---|---|---|
| SUMMARY | FAIL | FAIL | equal |
| a_audio_e2e | PASS | FAIL | worse |
| aligned_library_pages | PASS | PASS | equal |
| applet_popup | PASS | PASS | equal |
| b_controls_crawl | FAIL | PASS | better (main FAIL in base3 and gld5, PASS in fol1 and mem3; intermittent) |
| blank_content | PASS | PASS | equal |
| d25_idle | PASS | PASS | equal |
| detail_head_row | PASS | PASS | equal |
| f_open_budget | FAIL | FAIL | equal (FAIL also without the lane in base3 and fol1) |
| favorites_folders_kana | PASS | PASS | equal |
| files_drawers | PASS | PASS | equal |
| g_drag_storm | FAIL | FAIL | equal (FAIL also without the lane in base3 and fol1) |
| g_grid_min_4k | FAIL | FAIL | equal (FAIL also without the lane in base3 and fol1) |
| g_scroll_budget | FAIL | FAIL | equal (FAIL also without the lane in base3 and fol1) |
| g_scroll_storm | FAIL | FAIL | equal (FAIL also without the lane in base3 and fol1) |
| glass_see_through | PASS | PASS | equal |
| h_table_header | PASS | PASS | equal |
| home_three_tier | PASS | PASS | equal |
| hover_clean | PASS | PASS | equal |
| k_shortcuts | PASS | PASS | equal |
| l_virtual_list | PASS | PASS | equal |
| library_scan | SKIP | SKIP | equal (SKIP: no writable local music root) |
| locale_text | PASS | PASS | equal |
| m_resource_budget | FAIL | FAIL | equal (FAIL also without the lane in base3 and fol1) |
| nav_sync | PASS | PASS | equal |
| now_playing_stage | PASS | PASS | equal |
| p_locate | PASS | PASS | equal |
| q_queue_button | PASS | PASS | equal |
| q_queue_hud | PASS | PASS | equal |
| r_route_consistency | PASS | FAIL | worse |
| rest_layout | FAIL | FAIL | equal (FAIL also without the lane in base3 and fol1) |
| rh_chrome_layout | PASS | PASS | equal |
| scroll_thumb_place | FAIL | PASS | better (target) |
| settings_aligned | PASS | PASS | equal |
| settings_subpages | PASS | PASS | equal |
| v6_idle_covers | PASS | PASS | equal |
| v7_icon_size | PASS | PASS | equal |
| v8_idle_lyrics | PASS | PASS | equal |
| v9_gold_lines | FAIL | FAIL | equal (FAIL also in base3; PASS in fol1 and gld5) |
| v_open_stability | FAIL | PASS | better (main FAIL in base3, PASS in fol1, gld5 and mem3; intermittent) |
| w_window_lifecycle | PASS | PASS | equal |

Worse rows: a_audio_e2e (main PASS in base3, fol1, gld5; branch FAIL), r_route_consistency (main PASS in base3 and fol1, FAIL in gld5; branch FAIL in thm1, thm3, thm4). Neither item is in kd/main-defects.tsv.
