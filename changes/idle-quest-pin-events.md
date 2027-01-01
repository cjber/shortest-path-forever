### Fixed

- **Idle quest-pin event churn while the world map is closed.** `UI/QuestPins.lua` now unregisters its quest provider event listeners and skips queued pin scans while `WorldMapFrame` is hidden, re-attaching and refreshing when the map opens.
