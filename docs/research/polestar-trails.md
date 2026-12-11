# Polestar city trails against the 1.x walking map

Ticket: #1616 (map #1623). Question: how many of Polestar's player-recorded capital trails does the current 1.x walking map (`Nav/*.lua`, format 4) fail to cover, and where? Credit: the trail data is Polestar's (Fitz and Leffe), vendored as `tools/RoadTrails.lua`.

## Answer

- Trails cut at sample level: **3 to 15 percent of trail samples** per capital have no walkable node within the bake's 3 yd height rule (table below). That is 2,817 of 33,983 samples across six cities (8.3 percent). Undercity (15.0) and Ironforge (12.9) are worst; Darnassus (3.9) and Orgrimmar (4.9) best. Only 0 to 74 per city land off the map entirely (Undercity, Thunder Bluff 73 and 74); the rest land on a surface that is too far away in height.
- Cuts at step level are mostly not real: of 8-adjacent trail pairs the map cannot join node to node, nearly all (70 to 90 percent) involve an isolated duplicate node, and the runtime router (`Path.FindSync`) finds a route for all but 2 of the 19,419 checked. About 25 percent of those routes are longer than 1.5 times the straight line plus 4 yd, which marks the real detours.- Floors cannot be seeded from trails alone. A trail seed would drop 1,737 to 3,505 floors per city, but 70 to 80 percent are isolated nodes (dead already) and the rest includes whole rooftop and interior pieces no street trail passes.

## Data and method

**Trails are not ordered paths.** `tools/gen_roads.py` pins Polestar rev efce20f7ff9ffd76a3104a28661ad0911a96c1c0, file `addon/Polestar_Nav/Trails/Trails.lua` (`tools/gen_roads.py:33-36`). Each ADT tile carries a 128 by 128 set of cells (4.17 yd), each with a quarter-yard height and a weight of 1, 2 or 3 (3 to 9, 10 to 49, 50 or more distinct players). `encode_trails` (`tools/gen_roads.py:169`) maps each cell centre to the containing Nav cell, deduped per cell and level; `decode_trail_tile` is at `tools/gen_roads.py:157`. Records are six base64 characters: three for the Nav cell, three for height and weight. So "walk a trail end to end" here means walking 8-adjacent chains of trail cells.

**Sample rule.** The bake's own matcher (`tools/bake_road_coverage.lua`, `Grid.surface`, same-layer limit `gap < 3`) is the failure definition. `Grid.surface` (`Routing/PathGrid.lua:276`) returns the node nearest in height plus the gap; a sample fails when no node exists in the cell (off map) or the gap is 3 yd or more. `tools/bake_roads.lua` runs the bake (one child per map).

**Step rule.** A sample counts as the set of all nodes in its cell within 3 yd of its height (stacked duplicate surfaces otherwise give false cuts). For every 8-adjacent record pair with height difference of 3 yd or less I ran a bounded search over `neighbours()` (`Routing/PathGrid.lua:2071`; moves from `st.moves`, floor and drop links from `st.links`, decoded in `decodeLinks`, `Routing/PathGrid.lua:426`). Classes: direct both ways, detour within 400 expansions, longer, one way, none. Then I calibrated every no-walk pair with `Path.FindSync` (`Routing/Path.lua:2389`), which snaps endpoints (6 cells, 10 yd), so it can hide node-level cuts.

**Scope.** City discs around the capital hub, in the UnitPosition frame (x north, y west): Stormwind (-8832, 490, R 450), Ironforge (-4821, -1155, R 350), Undercity (1568, 268, R 450), Orgrimmar (1677, -4316, R 650), Thunder Bluff (-1197, 30, R 450), Darnassus (9947, 2482, R 450; hub set by hand). Polestar trails exist in 28 map-0 and 18 map-1 clusters; all have Nav data. Harness: a luajit script that appends an accessor to the PathGrid source (the `tools/check_nav_steps.lua` pattern) and decodes trails through the bake's code. Not committed.

## Failing samples per city

| City | Samples | Off map | Gap 3 yd or more | Failing | Median gap yd | Max gap yd |
|---|---|---|---|---|---|---|
| Stormwind | 6164 | 0 | 377 | 6.1% | 9.8 | 72.8 |
| Ironforge | 3763 | 8 | 476 | 12.9% | 9.2 | 377.5 |
| Undercity | 6141 | 73 | 849 | 15.0% | 7.2 | 168.8 |
| Orgrimmar | 7793 | 9 | 370 | 4.9% | 4.8 | 106.5 |
| Thunder Bluff | 5011 | 74 | 382 | 9.1% | 3.8 | 105.0 |
| Darnassus | 5111 | 12 | 187 | 3.9% | 4.0 | 38.5 |

Largest failing sites (24 yd bins; x, y, trail height h; n failing samples). The failing cell is the Nav cell containing (x, y); cluster tile origin is `(cx0 + k // ny) * 533.33`, `(cy0 + k % ny) * 533.33`.

- Stormwind: (-9023, 872, h 141.8, n 40); (-8999, 872, h 77.5, n 28); (-8808, 649, h 102.2, n 17).
- Ironforge: (-4844, -1007, h 482.8, n 34); (-4820, -983, h 501.5, n 34); (-4844, -983, h 495.2, n 27).
- Undercity: (1588, 267, h -55.8, n 34); (1588, 243, h -57.8, n 33); (1564, 267, h -47.8, n 32).
- Orgrimmar: (1660, -4342, h 28.8, n 12); (1612, -4318, h 10.8, n 11); (1827, -4374, h -2.5, n 9).
- Thunder Bluff: (-1055, -20, h 73.0, n 21); (-1055, -147, h 61.5, n 13); (-1317, 155, h 120.2, n 11).
- Darnassus: (10153, 2551, h 1322.0, n 14); (10153, 2575, h 1360.5, n 10); (10209, 2503, h 1376.8, n 8).

Full lists per city are 80 to 160 bins. Most sit over multi-level interiors (Ironforge forge and halls, Undercity ring, Stormwind canal and cathedral), where the trail height sits between two baked surfaces.

## Failing steps per city

| City | Adjacent pairs | Walk both ways | Detour | One way only | No node walk | Isolated node on an end | FindSync: no route |
|---|---|---|---|---|---|---|---|
| Stormwind | 16632 | 9225 | 1923 | 1 | 5483 | 4214 | 0 of 4000 |
| Ironforge | 9442 | 6163 | 942 | 3 | 2318 | 1653 | 0 of 2318 |
| Undercity | 14038 | 8579 | 1746 | 11 | 3693 | 2753 | 1 of 3693 |
| Orgrimmar | 22789 | 16796 | 2019 | 107 | 3852 | 3043 | 1 of 3852 |
| Thunder Bluff | 12458 | 8512 | 1144 | 54 | 2748 | 2316 | 0 of 2748 |
| Darnassus | 14475 | 10480 | 1444 | 38 | 2508 | 2238 | 0 of 2508 |

Reading: "no node walk" overstates cuts. The map keeps stacked duplicate surfaces (props, roofs over the same cell); a trail sample can land on an isolated twin. FindSync routes nearly all of them, mostly in a few yards. The trail data is unordered, so adjacency also pairs cells across thin walls and canals; counts are an upper bound. Hard residuals: Undercity and Orgrimmar one pair each with no route; Orgrimmar 23 pairs one way only and 84 direct one way (a drop that cannot climb back); Stormwind (1269 pairs) and Ironforge (665) with both ends in connected pieces. Top no-walk sites: Stormwind (-8808, 601, h 96.5), Ironforge (-4844, -983, h 443.8), Undercity (1516, 227, h -62.2), Orgrimmar (1946, -4653, h 23.8), Thunder Bluff (-1222, 28, h 131.8), Darnassus (9628, 2503, h 1331.8).

## Bake check sketch

Add `tools/check_trail_coverage.lua`, run after `bake_roads.lua` in the Nav gate:

1. Load Nav per map (`tools/load_nav.lua`) and `tools/RoadTrails.lua`; decode records as `tools/bake_road_coverage.lua` does.
2. For each record apply `Grid.surface` and `gap < 3`; collect fails (off map, gap).
3. For each 8-adjacent pair, run the bounded `neighbours()` search from set to set; collect pairs with no walk.
4. Exit non-zero on any fail not on an allowlist of intentional blockers, printing cluster, cell, trail height, gap or pair.

Measured runtime of the full analysis (samples, pair walks, plus extras, with FindSync on up to 4000 pairs): Ironforge 8.4 s, Thunder Bluff 9.3 s, Undercity 12.0 s, Darnassus 33.9 s, Orgrimmar 68.2 s, Stormwind 68.9 s; 201 s for six cities. A check limited to steps 1 to 4 skips FindSync and the closure and would be shorter (not timed separately). It needs the PathGrid internals, so it must expose them as `tools/check_nav_steps.lua` does. As it stands it would fail every city, so it needs the sample failures fixed first or an allowlist.

## Floor reachability seeded by trails

Today floors are kept by place seeding at component level (`tools/baker/gen_nav.py` docstring lines 8 to 12, `components()` about 331 to 470; places in `tools/baker/places.lua`: flight masters, docks and lift ends, portals, teleport landings). Dropped: components with no place, place components under MIN_COMPONENT polys, one-way drop pockets. Trails are not used.

Experiment: forward closure over directed links from trail-stood nodes (and from places) in each disc.

| City | Floors | Stood on by a trail | Reached from places | Reached from trails | Floors dropped by trail seed | Of those isolated node | Piece of 10 or more |
|---|---|---|---|---|---|---|---|
| Stormwind | 5768 | 1056 | 2543 | 3306 | 2462 | 2011 | 130 |
| Ironforge | 4988 | 1542 | 1468 | 2374 | 2614 | 2115 | 191 |
| Undercity | 4268 | 1771 | 844 | 2531 | 1737 | 1363 | 135 |
| Orgrimmar | 7991 | 864 | 3910 | 4486 | 3505 | 2753 | 312 |
| Thunder Bluff | 1606 | 402 | 116 | 550 | 1056 | 878 | 75 |
| Darnassus | 3555 | 478 | 1088 | 1449 | 2106 | 1678 | 225 |

Trails reach a superset of what places reach in every city (seeding from both adds nothing over trails: for example Ironforge 2373 against 2374). So trails are the larger seed, but:

- Most floors a trail seed would drop are isolated single nodes, 78 to 82 percent of them. These are junk; dropping them is safe but the place-based baker could drop them with a size rule instead of trails.
- The rest are real surfaces no street trail passes: Stormwind terrain under the city (z 60 to 340, bands 60+ to 320+), Ironforge z 480 to 880 (band 500+ alone is 628), Undercity z -100 to 200, Orgrimmar z -40 to 360 (band 20 to 60 holds 1978), Thunder Bluff z -20 to 180, Darnassus z 1280 to 1460. Largest dropped connected pieces: Stormwind 8069-node piece (83 floors, z 31 to 234, centre -8956, 414), Ironforge 4929 (120 floors, z 529 to 875, centre -4817, -1091), Orgrimmar 12627 (152 floors, centre 1626, -4496), Darnassus 6357 (166 floors, centre 9865, 2388), Thunder Bluff 6522 (42 floors), Undercity 3088 and 2611.
- Verdict: **partial**. Trail points can seed reachability as a second seed beside places for floors in the 10-node-or-larger connected pieces they stand on, but cannot be the only seed. A floor that only roofs, interiors and cliffs reach would be dropped, and nothing in the data says players cannot stand there.

## Caveats

- Counts rely on 8-adjacency of an unordered cell set and on Nav cell size (7.96 yd, 4.17 yd trail cells).
- The Darnassus hub is hand set; radii were chosen from hub-distance histograms.
- FindSync snaps endpoints; node-level "no walk" is therefore a lower bound on what the runtime can fix and an upper bound on real cuts.
- Heights above (z) are trail height in the same frame as the Nav.
