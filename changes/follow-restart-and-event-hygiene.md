### Fixed

- **Following a party member works again after stopping.** Starting a second follow in the same session now re-attaches its update driver instead of freezing at the initial destination.
- **Reduced idle event work while the world map is closed or in groups.** Companion-pin mouse listeners only run while the world map is open, Questie click detection waits for Questie to load, and the guide arrow only listens to the player's own quest log updates.
