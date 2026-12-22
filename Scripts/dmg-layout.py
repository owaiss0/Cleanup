from pathlib import Path

application = Path(defines["app"])
files = [str(application)]
symlinks = {"Applications": "/Applications"}
hide_extension = [application.name]
icon = str(application / "Contents" / "Resources" / "Cleanup.icns")
format = "UDZO"

background = defines["background"]
window_rect = ((180, 160), (560, 320))
default_view = "icon-view"
show_toolbar = False
show_sidebar = False
show_status_bar = False
show_pathbar = False
show_tab_view = False
show_icon_preview = False
arrange_by = None
icon_size = 96
text_size = 14
label_pos = "bottom"
icon_locations = {application.name: (140, 204), "Applications": (420, 204)}
