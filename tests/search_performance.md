# Journey display

## Display contract

`search_spec.lua` checks hidden candidates, the three-second grace period, atomic settlement,
both inclusive switch thresholds, comparison against measured costs of the original legs,
invalid-route replacement, one final swap, silent background searches, cache eviction and clear.
`search_ui.lua` checks actual map/minimap layers, destination pins, the grey loading row,
the stock spinner, idle Guide/compass, committed totals and releasing closed-map pin geometry.
Geometry for a grace preview does not take budget from the ongoing cost proof.

The tracker spinner is SharedXML's `SpinnerTemplate`, Group Finder's 16 px ring and sparks.
While a grace-period route is on screen, its stroke layer pulses through a native alpha
animation, 1.2 seconds eased at both ends. Half-second walked-leg trimming and minimap
arrival fading retain their existing harness coverage.

