"""UI/Broker.lua's display-bar launcher tooltip."""

from wowmock import NORMAL, TooltipLine, scene, tooltip  # ty: ignore[import-not-found]


def render(ui):
    # UI/Broker.lua's OnTooltipShow during the tracker scene's journey, with a RestedXP guide to resume: the title in
    # GameTooltip_SetTitle's white, the journey in GameTooltip_AddNormalLine's gold and the clicks in
    # GameTooltip_AddInstructionLine's GREEN_FONT_COLOR.
    green = (0.1, 1.0, 0.1)
    tip = tooltip(
        ui,
        [
            TooltipLine("Shortest Path"),
            TooltipLine("Journey to Silithus", NORMAL),
            TooltipLine("Left-click: open settings", green),
            TooltipLine("Shift-click: resume the RestedXP guide", green),
        ],
    )
    return scene(ui, [(tip, 0, 0)])
