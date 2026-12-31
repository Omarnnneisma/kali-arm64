#!/bin/bash
# Paint the guest one way or the other.
#
#   apply-theme.sh calm|technical|focus [rootfs-prefix]
#
# Everything it writes is a real configuration file the desktop reads: the panel
# layout, the window manager's decorations, the desktop backdrop, the terminal
# palette and the GTK accent. Nothing here needs a compositor, animation or
# blur, so it costs the same frames on an Exynos as the default XFCE does.
#
# The colours and the mark come from palette.env next to this script, which is
# also where the app's blue is written down, so the two stay one identity.

set -euo pipefail

DIRECTION="${1:-calm}"
PREFIX="${2:-}"
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

case "$DIRECTION" in
  calm|technical|focus) ;;
  *) echo "unknown direction: $DIRECTION" >&2; exit 2 ;;
esac

# The script is installed in two places: the repository, and /usr/local/bin on
# the device, where palette.env and the wallpaper drawer live in the share
# directory. Look next to the script first, then where the image keeps them.
PALETTE="$HERE/palette.env"
[ -f "$PALETTE" ] || PALETTE=/usr/local/share/exe2arm/theme/palette.env
DRAWER="$HERE/make-wallpaper.py"
[ -f "$DRAWER" ] || DRAWER=/usr/local/share/exe2arm/theme/make-wallpaper.py
[ -f "$PALETTE" ] || { echo "cannot find palette.env" >&2; exit 1; }
[ -f "$DRAWER" ] || { echo "cannot find make-wallpaper.py" >&2; exit 1; }

# shellcheck disable=SC1090
. "$PALETTE"

case "$DIRECTION" in
  calm)
    BG=$CALM_BG; SURFACE=$CALM_SURFACE; SURFACE2=$CALM_SURFACE_2
    BORDER=$CALM_BORDER; TEXT=$CALM_TEXT; MUTED=$CALM_MUTED; FONT=$CALM_FONT
    MONO="DejaVu Sans Mono 9"; AUTOHIDE=$CALM_PANEL_AUTOHIDE; TITLE_OFFSET=$CALM_TITLE_OFFSET ;;
  technical)
    BG=$TECH_BG; SURFACE=$TECH_SURFACE; SURFACE2=$TECH_SURFACE_2
    BORDER=$TECH_BORDER; TEXT=$TECH_TEXT; MUTED=$TECH_MUTED; FONT=$TECH_FONT
    MONO=$TECH_MONO; AUTOHIDE=$TECH_PANEL_AUTOHIDE; TITLE_OFFSET=$TECH_TITLE_OFFSET ;;
  focus)
    BG=$FOCUS_BG; SURFACE=$FOCUS_SURFACE; SURFACE2=$FOCUS_SURFACE_2
    BORDER=$FOCUS_BORDER; TEXT=$FOCUS_TEXT; MUTED=$FOCUS_MUTED; FONT=$FOCUS_FONT
    MONO="DejaVu Sans Mono 10"; AUTOHIDE=$FOCUS_PANEL_AUTOHIDE; TITLE_OFFSET=$FOCUS_TITLE_OFFSET ;;
esac

X="$PREFIX"
CONF="$X/etc/xdg/xfce4/xfconf/xfce-perchannel-xml"
BG_DIR="$X/usr/share/backgrounds"
BRAND="$X/usr/share/exe2arm/brand"
PANEL_RC="$X/etc/xdg/xfce4/panel"
WALLPAPER="$BG_DIR/exe2arm-$DIRECTION.png"

install -d "$CONF" "$BG_DIR" "$BRAND" "$X/etc/gtk-3.0" \
           "$X/etc/xdg/xfce4/terminal" "$PANEL_RC" \
           "$X/usr/local/share/exe2arm/themes"

rgba() { # hex -> three xfconf doubles
  awk -v r=$((16#${1:0:2})) -v g=$((16#${1:2:2})) -v b=$((16#${1:4:2})) \
    'BEGIN { printf "%.6f %.6f %.6f\n", r/255, g/255, b/255 }'
}

# --- the backdrop ----------------------------------------------------------
# The guest is opened forced landscape on his phone, so the wide drawing is
# made at that shape (1830x824, the panel turned sideways) rather than at a
# generic 16:9. A picture drawn at the screen's own shape needs no cropping,
# and the mark stays where it was put.
python3 "$DRAWER" --mode "$DIRECTION" \
  --width 1080 --height 2400 --out "$WALLPAPER" \
  --accent "$ACCENT" --accent-deep "$ACCENT_DEEP" --bg "$BG" --bg2 "$SURFACE2"
python3 "$DRAWER" --mode "$DIRECTION" \
  --width 1830 --height 824 --out "$BG_DIR/exe2arm-$DIRECTION-wide.png" \
  --accent "$ACCENT" --accent-deep "$ACCENT_DEEP" --bg "$BG" --bg2 "$SURFACE2"

# The mark on its own: the same four-pane window the app's icon uses.
cat > "$BRAND/mark.svg" <<SVG
<svg xmlns="http://www.w3.org/2000/svg" width="108" height="108" viewBox="0 0 108 108">
  <rect x="18" y="18" width="72" height="72" rx="13" fill="none" stroke="#$ACCENT" stroke-width="5"/>
  <rect x="28" y="28" width="21" height="21" rx="3" fill="#$ACCENT"/>
  <rect x="59" y="28" width="21" height="21" rx="3" fill="#$ACCENT"/>
  <rect x="28" y="59" width="21" height="21" rx="3" fill="#$ACCENT"/>
  <rect x="59" y="59" width="21" height="21" rx="3" fill="#$ACCENT_DEEP"/>
</svg>
SVG

read -r BG_R BG_G BG_B <<<"$(rgba "$BG")"
read -r SURFACE_R SURFACE_G SURFACE_B <<<"$(rgba "$SURFACE")"

cat > "$CONF/xfce4-desktop.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-desktop" version="1.0">
  <property name="backdrop" type="empty">
    <property name="screen0" type="empty">
      <property name="monitor0" type="empty">
        <property name="workspace0" type="empty">
          <property name="last-image" type="string" value="$WALLPAPER"/>
          <property name="image-style" type="int" value="5"/>
          <property name="color-style" type="int" value="0"/>
          <property name="rgba1" type="array">
            <value type="double" value="$BG_R"/>
            <value type="double" value="$BG_G"/>
            <value type="double" value="$BG_B"/>
            <value type="double" value="1.000000"/>
          </property>
        </property>
      </property>
    </property>
  </property>
  <property name="desktop-icons" type="empty">
    <property name="style" type="int" value="2"/>
    <property name="file-icons" type="empty">
      <property name="show-filesystem" type="bool" value="false"/>
      <property name="show-home" type="bool" value="true"/>
      <property name="show-trash" type="bool" value="false"/>
    </property>
  </property>
</channel>
XML

# --- the panel -------------------------------------------------------------
# Never a taskbar. Calm is a slim top bar with the mark at the left; technical
# is a narrow dock on the left edge plus a hairline status bar; focus is one
# dock across the bottom centre and nothing else.
#
# Panel position codes: p=6 is the top edge, p=2 the left edge, p=10 the bottom.
# The dock items are written as type:argument, and each plugin instance gets the
# rc file xfce4-panel expects for it.
build_panels() {
  local specs_text="$1"
  local -a specs=()
  mapfile -t specs <<<"$specs_text"
  local panel_count=0
  local spec
  for spec in "${specs[@]}"; do
    [ -n "$spec" ] && panel_count=$((panel_count + 1))
  done

  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<channel name="xfce4-panel" version="1.0">'
    echo '  <property name="configversion" type="uint" value="2"/>'
    echo '  <property name="panels" type="array">'
    local i=1
    while [ "$i" -le "$panel_count" ]; do
      echo "    <value type=\"int\" value=\"$i\"/>"
      i=$((i + 1))
    done
  } > "$CONF/xfce4-panel.xml"

  local panel_id=1 global=0 sep_n=0 clock_n=0 launcher_n=0 whisker_n=0
  local plugins_xml=""

  for spec in "${specs[@]}"; do
    [ -n "$spec" ] || continue
    local position="${spec%%#*}"
    local rest="${spec#*#}"
    local length="${rest%%#*}"
    rest="${rest#*#}"
    local size="${rest%%#*}"
    local items="${rest#*#}"

    {
      echo "    <property name=\"panel-$panel_id\" type=\"empty\">"
      echo "      <property name=\"position\" type=\"string\" value=\"$position\"/>"
      echo "      <property name=\"length\" type=\"double\" value=\"$length\"/>"
      echo '      <property name="position-locked" type="bool" value="true"/>'
      echo "      <property name=\"size\" type=\"uint\" value=\"$size\"/>"
      echo '      <property name="icon-size" type="uint" value="18"/>'
      echo '      <property name="background-style" type="uint" value="1"/>'
      echo '      <property name="background-rgba" type="array">'
      echo "        <value type=\"double\" value=\"$SURFACE_R\"/>"
      echo "        <value type=\"double\" value=\"$SURFACE_G\"/>"
      echo "        <value type=\"double\" value=\"$SURFACE_B\"/>"
      echo '        <value type="double" value="1.000000"/>'
      echo '      </property>'
      echo "      <property name=\"autohide\" type=\"uint\" value=\"${AUTOHIDE:-2}\"/>"
      echo '      <property name="disable-struts" type="bool" value="false"/>'
      echo '      <property name="enter-opacity" type="uint" value="100"/>' 
      echo '      <property name="leave-opacity" type="uint" value="100"/>'
      echo '      <property name="plugin-ids" type="array">'
    } >> "$CONF/xfce4-panel.xml"

    local pid=$((global + 1))
    local item
    for item in $items; do
      echo "        <value type=\"int\" value=\"$pid\"/>" >> "$CONF/xfce4-panel.xml"
      pid=$((pid + 1))
    done
    echo '      </property>' >> "$CONF/xfce4-panel.xml"
    echo '    </property>' >> "$CONF/xfce4-panel.xml"

    pid=$((global + 1))
    for item in $items; do
      local type="${item%%:*}"
      local arg="${item#*:}"
      [ "$type" = "$item" ] && arg=""
      plugins_xml="$plugins_xml
    <property name=\"plugin-$pid\" type=\"string\" value=\"$type\"/>"
      case "$type" in
        whiskermenu)
          # A word, not an icon: no stock XFCE logo, and nothing that would
          # have to change if the app's mark changes.
          whisker_n=$((whisker_n + 1))
          case "$DIRECTION" in
            technical)
              printf '[Configuration]\nbutton-title=menu\nshow-button-icon=false\nshow-button-title=true\nbutton-single-row=false\nmenu-width=320\nmenu-height=440\n' \
                > "$PANEL_RC/whiskermenu-$whisker_n.rc" ;;
            *)
              printf '[Configuration]\nbutton-title=Apps\nshow-button-icon=false\nshow-button-title=true\nmenu-width=340\nmenu-height=480\n' \
                > "$PANEL_RC/whiskermenu-$whisker_n.rc" ;;
          esac ;;
        launcher)
          launcher_n=$((launcher_n + 1))
          printf '[Configuration]\nitems=%s\n' "$arg" > "$PANEL_RC/launcher-$launcher_n.rc" ;;
        separator)
          sep_n=$((sep_n + 1))
          printf '[Configuration]\nexpand=%s\nstyle=0\n' "${arg:-true}" > "$PANEL_RC/separator-$sep_n.rc" ;;
        clock)
          clock_n=$((clock_n + 1))
          printf '[Configuration]\ndigital-layout=digital\ndigital-time-format=%%H:%%M\ndigital-date-format=%%a %%d %%b\nfont=%s\nmode=2\n' \
            "$MONO" > "$PANEL_RC/clock-$clock_n.rc" ;;
      esac
      pid=$((pid + 1))
    done
    global=$((pid - 1))
    panel_id=$((panel_id + 1))
  done

  {
    # Close the panels array before the plugins property: leaving it open makes
    # the file unparseable, and the panel then silently starts with nothing.
    echo '  </property>'
    echo '  <property name="plugins" type="empty">'
    printf '%s\n' "$plugins_xml"
    echo '  </property>'
    echo '</channel>'
  } >> "$CONF/xfce4-panel.xml"

  cp "$CONF/xfce4-panel.xml" "$X/etc/xdg/xfce4/panel/default.xml"
}

case "$DIRECTION" in
  calm)
    # Calm's bar carries five things. Across a full 1830 pixel width they bunch
    # into the left ninth and the rest of the bar is empty, which reads as a
    # fragment rather than a bar, so the bar is only as wide as its contents.
    build_panels "p=6;x=0;y=0#38#34#whiskermenu launcher:xfce4-terminal.desktop launcher:pcmanfm.desktop launcher:firefox-esr.desktop separator:true clock" ;;
  technical)
    build_panels "p=12;x=0;y=0#100#52#whiskermenu launcher:xfce4-terminal.desktop launcher:pcmanfm.desktop launcher:firefox-esr.desktop launcher:libreoffice-writer.desktop separator:true clock
p=6;x=0;y=0#100#22#separator:true systray clock" ;;
  focus)
    build_panels "p=10;x=0;y=0#62#56#whiskermenu launcher:xfce4-terminal.desktop launcher:firefox-esr.desktop launcher:pcmanfm.desktop separator:true clock" ;;
esac

# --- window decorations ----------------------------------------------------
cat > "$CONF/xfwm4.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="title_font" type="string" value="$FONT Bold"/>
    <property name="title-vertical-offset" type="int" value="${TITLE_OFFSET:-0}"/>
    <property name="full_width_title" type="bool" value="false"/>
    <property name="button_offset" type="int" value="0"/>
    <property name="button_spacing" type="int" value="2"/>
    <property name="maximized_offset" type="int" value="0"/>
    <property name="title_alignment" type="string" value="center"/>
    <property name="title_shadow" type="string" value="under"/>
    <property name="button_layout" type="string" value="O|H"/>
    <property name="double_click_action" type="string" value="maximize"/>
    <property name="snap_to_border" type="bool" value="true"/>
    <property name="snap_to_windows" type="bool" value="false"/>
    <property name="use_compositing" type="bool" value="false"/>
  </property>
</channel>
XML

# --- the terminal ----------------------------------------------------------
cat > "$X/etc/xdg/xfce4/terminal/terminalrc" <<RC
[Configuration]
FontName=$MONO
MiscAlwaysShowTabs=FALSE
MiscBell=FALSE
MiscCursorBlinks=FALSE
MiscCursorShape=TERMINAL_CURSOR_SHAPE_BLOCK
MiscDefaultGeometry=100x28
TitleMode=TERMINAL_TITLE_REPLACE
Title=exe2arm
MiscMouseAutohide=TRUE
MiscToolbar=FALSE
MiscMenubarDefault=FALSE
ColorForeground=#$TEXT
ColorBackground=#$BG
ColorCursor=#$ACCENT
ColorBold=#$TEXT
ColorPalette=#$SURFACE2;#F07178;#7FD962;#E6B450;#82AAFF;#C792EA;#5CCFE6;#C9D1D9;#1B2430;#FF8F8F;#A6E3A1;#FFD580;#A6C1FF;#D4BFFF;#89DDFF;#FFFFFF
RC

# --- the GTK accent --------------------------------------------------------
cat > "$X/etc/gtk-3.0/gtk.css" <<CSS
/* One accent, the app's blue, wherever GTK would otherwise use its own. */
@define-color theme_selected_bg_color #$ACCENT;
@define-color theme_selected_fg_color #FFFFFF;
@define-color accent_color #$ACCENT;
@define-color accent_bg_color #$ACCENT;
@define-color accent_fg_color #FFFFFF;
@define-color borders #$BORDER;

*:selected, *:selected:focus { background-color: #$ACCENT; color: #FFFFFF; }
tooltip { background-color: #$SURFACE; color: #$TEXT; border: 1px solid #$BORDER; }
CSS

# --- a fresh user gets the same thing --------------------------------------
for d in "$X/root" "$X/etc/skel"; do
  install -d "$d/.config/xfce4/xfconf/xfce-perchannel-xml" "$d/.config/gtk-3.0"
  cp "$CONF"/*.xml "$d/.config/xfce4/xfconf/xfce-perchannel-xml/"
  cp "$X/etc/gtk-3.0/gtk.css" "$d/.config/gtk-3.0/gtk.css"
  cat > "$d/.config/gtk-3.0/settings.ini" <<GTK
[Settings]
gtk-theme-name=Kali-Dark
gtk-icon-theme-name=Flat-Remix-Blue-Dark
gtk-font-name=$FONT
gtk-application-prefer-dark-theme=1
gtk-cursor-theme-name=Adwaita
GTK
done

echo "$DIRECTION" > "$X/usr/local/share/exe2arm/themes/current"
echo "applied $DIRECTION"
