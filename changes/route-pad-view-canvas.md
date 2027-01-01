### Fixed

- **Route line sizing on OpenMap's controller view.** `RoutePin:Draw` now reads dimensions and map ID from the active controller view instead of Blizzard's hidden map canvas underneath, keeping the route line aligned with stop pins when the two canvases differ.
