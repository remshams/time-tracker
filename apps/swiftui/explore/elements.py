"""The accessibility tree of the app, as the UI test driver reports it: naming, matching and printing elements."""

from __future__ import annotations

from dataclasses import dataclass, field


# XCUIElement.ElementType, by raw value.
ROLES = dict(enumerate((
    "Any", "Other", "Application", "Group", "Window", "Sheet", "Drawer", "Alert", "Dialog", "Button", "RadioButton",
    "RadioGroup", "CheckBox", "DisclosureTriangle", "PopUpButton", "ComboBox", "MenuButton", "ToolbarButton",
    "Popover", "Keyboard", "Key", "NavigationBar", "TabBar", "TabGroup", "Toolbar", "StatusBar", "Table", "TableRow",
    "TableColumn", "Outline", "OutlineRow", "Browser", "CollectionView", "Slider", "PageIndicator",
    "ProgressIndicator", "ActivityIndicator", "SegmentedControl", "Picker", "PickerWheel", "Switch", "Toggle", "Link",
    "Image", "Icon", "SearchField", "ScrollView", "ScrollBar", "StaticText", "TextField", "SecureTextField",
    "DatePicker", "TextView", "Menu", "MenuItem", "MenuBar", "MenuBarItem", "Map", "WebView", "IncrementArrow",
    "DecrementArrow", "Timeline", "RatingIndicator", "ValueIndicator", "SplitGroup", "Splitter",
    "RelevanceIndicator", "ColorWell", "HelpTag", "Matte", "DockItem", "Ruler", "RulerMarker", "Grid",
    "LevelIndicator", "Cell", "LayoutArea", "LayoutItem", "Handle", "Stepper", "Tab", "TouchBar", "StatusItem")))
CONTAINERS = ("Other", "Group", "Any")
# Only for these does it mean something to be disabled. The app's windows and rows always say so.
CONTROLS = ("Button", "RadioButton", "CheckBox", "DisclosureTriangle", "PopUpButton", "ComboBox", "MenuButton",
            "ToolbarButton", "Slider", "SegmentedControl", "Switch", "Toggle", "Link", "SearchField", "TextField",
            "SecureTextField", "DatePicker", "TextView", "MenuItem", "MenuBarItem", "Stepper", "Tab", "StatusItem")
# An element that reaches out of one of these isn't on screen there.
CLIPS = ("Window", "Dialog", "Sheet", "ScrollView")
# These lie above the rest of their window and take its clicks.
OVERLAYS = ("Sheet", "Menu", "Popover", "Dialog")
FLAGS = ("focused", "selected", "disabled", "offscreen", "hidden")


@dataclass(eq=False)
class Element:
    role: str
    id: str
    label: str
    title: str
    value: str | None
    placeholder: str | None
    flags: list[str]
    # x, y, width and height in screen points from the top left, or None for an element that isn't shown.
    frame: tuple[float, float, float, float] | None
    ancestors: list["Element"] = field(repr=False)

    @property
    def names(self) -> list[str]:
        return [text for text in (self.label, self.title, self.value) if text]

    @property
    def center(self) -> tuple[float, float] | None:
        if self.frame is None:
            return None
        x, y, width, height = self.frame
        return x + width / 2, y + height / 2

    def contains(self, point: tuple[float, float]) -> bool:
        if self.frame is None:
            return False
        x, y, width, height = self.frame
        return x <= point[0] < x + width and y <= point[1] < y + height

    def fields(self) -> dict:
        return {"role": self.role, "id": self.id, "label": self.label, "title": self.title, "value": self.value,
                "placeholder": self.placeholder, "flags": self.flags, "frame": self.frame}

    def __str__(self) -> str:
        text = self.role
        if name := self.label or self.title:
            text += f" {name!r}"
        if self.id:
            text += f" #{self.id}"
        if self.value is not None and self.value != name:
            text += f" value={self.value!r}"
        if self.placeholder and not self.value:
            text += f" placeholder={self.placeholder!r}"
        if self.flags:
            text += f" [{', '.join(self.flags)}]"
        if self.frame:
            x, y, width, height = self.frame
            text += f" @{x:.0f},{y:.0f} {width:.0f}x{height:.0f}"
        return text


def flatten(node: dict, ancestors: list[Element] | None = None) -> list[Element]:
    """Every element of the driver's tree, parents before their children."""
    ancestors = ancestors or []
    frame = tuple(node["frame"]) if "frame" in node else None
    flags = [name for name in ("focused", "selected") if node.get(name)]
    role = ROLES.get(node["type"], str(node["type"]))
    if role in CONTROLS and not node.get("enabled", True):
        flags.append("disabled")
    element = Element(role=role, id=node.get("id", ""),
                      label=node.get("label", ""), title=node.get("title", ""), value=node.get("value"),
                      placeholder=node.get("placeholder"), flags=flags, frame=frame, ancestors=ancestors)
    if frame is None:
        flags.append("hidden")
    elif any(clip.role in CLIPS and clip.frame and not clip.contains(element.center) for clip in ancestors):
        flags.append("offscreen")
    found = [element]
    for child in node.get("children", []):
        found += flatten(child, [*ancestors, element])
    return found


def matching(elements: list[Element], options) -> list[Element]:
    """The shown elements that fit every given option: role, id, name, contains, value and flag."""

    def fits(element: Element) -> bool:
        return ("hidden" not in element.flags
                and (options.role is None or element.role.lower() == options.role.lower())
                and (options.id is None or element.id == options.id)
                and (options.name is None or options.name in element.names)
                and (options.contains is None or any(options.contains in name for name in element.names))
                and (options.value is None or element.value == options.value)
                and (options.flag is None or options.flag in element.flags))

    return [element for element in elements if fits(element)]


def click_problem(element: Element, elements: list[Element]) -> str | None:
    """Why a click on the element's center wouldn't reach it, or None. A tester can't click what isn't visible."""
    if "offscreen" in element.flags:
        return "it is scrolled or cut off, so its center isn't visible. Use `scroll` or `resize` first"
    for other in elements:
        if (other.role in OVERLAYS and other is not element and other not in element.ancestors
                and element not in other.ancestors and other.contains(element.center)):
            return f"{other} covers it. Click with --at if you want to hit what is on top"
    return None


def takes_background_keys(elements: list[Element]) -> bool:
    """Whether Quick Track or a menu is open. Only these get plain keys while another app is in front."""
    return any("hidden" not in element.flags and (element.id.startswith("quick-track.") or element.role == "Menu")
               for element in elements)


def lines(elements: list[Element], *, everything: bool, grep: str | None) -> list[str]:
    """The tree as indented text. Without `everything`, it leaves out what isn't shown and nameless containers."""
    printed: set[Element] = set()
    result = []
    for element in elements:
        nameless = element.role in CONTAINERS and not (element.names or element.id or element.flags)
        if not everything and ("hidden" in element.flags or nameless):
            continue
        printed.add(element)
        depth = sum(ancestor in printed for ancestor in element.ancestors)
        text = str(element)
        if grep is None or grep.lower() in text.lower():
            result.append("  " * depth + text)
    return result
