//! What is on the screen, as the driver reports it: naming, matching and printing elements.

use std::cmp::Ordering;
use std::fmt;

use serde::{Deserialize, Serialize};

// The roles that mean something to this program. PROTOCOL.md tells the authors of drivers.
/// `tree` leaves these out when they have no name.
const CONTAINERS: &[&str] = &["Other", "Group", "Any"];
/// An element that reaches out of one of these isn't on screen there.
const CLIPS: &[&str] = &["Window", "Dialog", "Sheet", "ScrollView"];
/// These lie above the rest of their window and take its clicks.
const OVERLAYS: &[&str] = &["Sheet", "Menu", "Popover", "Dialog"];

/// An element as the driver sends it.
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Node {
    pub role: String,
    pub id: String,
    pub label: String,
    pub title: String,
    pub value: Option<String>,
    pub placeholder: Option<String>,
    pub disabled: bool,
    pub selected: bool,
    pub focused: bool,
    pub frame: Option<Frame>,
    /// Its place among the app's windows, lower is further in front. None when the driver can't tell.
    pub order: Option<i64>,
    pub children: Vec<Node>,
}

/// x, y, width and height in screen points from the top left.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
pub struct Frame(pub f64, pub f64, pub f64, pub f64);

impl Frame {
    pub fn center(self) -> (f64, f64) {
        (self.0 + self.2 / 2.0, self.1 + self.3 / 2.0)
    }

    fn contains(self, (x, y): (f64, f64)) -> bool {
        (self.0..self.0 + self.2).contains(&x) && (self.1..self.1 + self.3).contains(&y)
    }
}

/// What a mouse command does at an element.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Aim {
    /// Hovering, scrolling and dropping also work over a disabled element.
    Point,
    Click,
}

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize, clap::ValueEnum)]
#[serde(rename_all = "lowercase")]
pub enum Flag {
    Focused,
    Selected,
    Disabled,
    Offscreen,
    /// It isn't shown, such as an item of a closed menu.
    #[value(skip)]
    Hidden,
}

#[derive(Clone, Debug, Serialize)]
pub struct Element {
    pub role: String,
    pub id: String,
    pub label: String,
    pub title: String,
    pub value: Option<String>,
    pub placeholder: Option<String>,
    pub flags: Vec<Flag>,
    pub frame: Option<Frame>,
    #[serde(skip)]
    order: Option<i64>,
    /// Positions in the `Screen`, the outermost first.
    #[serde(skip)]
    ancestors: Vec<usize>,
}

impl Element {
    fn names(&self) -> impl Iterator<Item = &str> {
        [Some(&self.label), Some(&self.title), self.value.as_ref()]
            .into_iter()
            .flatten()
            .map(String::as_str)
            .filter(|name| !name.is_empty())
    }

    fn is(&self, flag: Flag) -> bool {
        self.flags.contains(&flag)
    }

    fn has_role(&self, roles: &[&str]) -> bool {
        roles.contains(&self.role.as_str())
    }

    fn contains(&self, point: (f64, f64)) -> bool {
        self.frame.is_some_and(|frame| frame.contains(point))
    }

    pub fn depth(&self) -> usize {
        self.ancestors.len()
    }
}

impl fmt::Display for Element {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.role)?;
        let name = if self.label.is_empty() {
            &self.title
        } else {
            &self.label
        };
        if !name.is_empty() {
            write!(f, " {name:?}")?;
        }
        if !self.id.is_empty() {
            write!(f, " #{}", self.id)?;
        }
        if let Some(value) = self
            .value
            .as_ref()
            .filter(|value| *value != name || value.is_empty())
        {
            write!(f, " value={value:?}")?;
        }
        if let Some(placeholder) = self.placeholder.as_ref().filter(|text| !text.is_empty())
            && self.value.as_ref().is_none_or(String::is_empty)
        {
            write!(f, " placeholder={placeholder:?}")?;
        }
        if !self.flags.is_empty() {
            let flags: Vec<_> = self
                .flags
                .iter()
                .map(|flag| format!("{flag:?}").to_lowercase())
                .collect();
            write!(f, " [{}]", flags.join(", "))?;
        }
        if let Some(Frame(x, y, width, height)) = self.frame {
            write!(f, " @{x:.0},{y:.0} {width:.0}x{height:.0}")?;
        }
        Ok(())
    }
}

/// Which elements a command means. Every given option must fit.
#[derive(Clone, Debug, Default, Deserialize, PartialEq, clap::Args)]
#[serde(default, deny_unknown_fields)]
pub struct Wanted {
    /// For example Button, StaticText or MenuItem
    #[arg(long)]
    pub role: Option<String>,
    /// The accessibility identifier, which `tree` shows after #
    #[arg(long)]
    pub id: Option<String>,
    /// The beginning of the accessibility identifier
    #[arg(long)]
    pub id_prefix: Option<String>,
    /// The whole label, title or value. Given several times, one of them must fit
    #[arg(long, allow_hyphen_values = true)]
    pub name: Vec<String>,
    /// A part of the label, title or value
    #[arg(long, allow_hyphen_values = true)]
    pub contains: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    pub value: Option<String>,
    #[arg(long)]
    pub flag: Option<Flag>,
}

impl Wanted {
    fn fits(&self, element: &Element) -> bool {
        !element.is(Flag::Hidden)
            && self
                .role
                .as_ref()
                .is_none_or(|role| element.role.eq_ignore_ascii_case(role))
            && self.id.as_ref().is_none_or(|id| element.id == *id)
            && self
                .id_prefix
                .as_ref()
                .is_none_or(|prefix| element.id.starts_with(prefix))
            && (self.name.is_empty()
                || element
                    .names()
                    .any(|name| self.name.iter().any(|wanted| wanted == name)))
            && self
                .contains
                .as_ref()
                .is_none_or(|part| element.names().any(|name| name.contains(part)))
            && self
                .value
                .as_ref()
                .is_none_or(|value| element.value.as_ref() == Some(value))
            && self.flag.is_none_or(|flag| element.is(flag))
    }
}

/// Every element of the driver's tree, parents before their children.
#[derive(Debug)]
pub struct Screen(Vec<Element>);

impl Screen {
    pub fn new(root: Node) -> Self {
        let mut screen = Self(Vec::new());
        screen.add(root, &[]);
        screen
    }

    fn add(&mut self, node: Node, ancestors: &[usize]) {
        let mut flags = Vec::new();
        for (flag, set) in [
            (Flag::Focused, node.focused),
            (Flag::Selected, node.selected),
            (Flag::Disabled, node.disabled),
        ] {
            if set {
                flags.push(flag);
            }
        }
        match node.frame {
            None => flags.push(Flag::Hidden),
            Some(frame) => {
                let cuts_off = |clip: &Element| {
                    clip.has_role(CLIPS)
                        && clip
                            .frame
                            .is_some_and(|clip| !clip.contains(frame.center()))
                };
                // A menu or popover may reach out of its window, so the search ends there.
                let last = ancestors
                    .iter()
                    .rev()
                    .map(|&ancestor| &self.0[ancestor])
                    .find(|ancestor| cuts_off(ancestor) || ancestor.has_role(OVERLAYS));
                if !OVERLAYS.contains(&node.role.as_str()) && last.is_some_and(cuts_off) {
                    flags.push(Flag::Offscreen);
                }
            }
        }
        let position = self.0.len();
        self.0.push(Element {
            role: node.role,
            id: node.id,
            label: node.label,
            title: node.title,
            value: node.value,
            placeholder: node.placeholder,
            flags,
            frame: node.frame,
            order: node.order,
            ancestors: ancestors.to_vec(),
        });
        let path = [ancestors, &[position]].concat();
        for child in node.children {
            self.add(child, &path);
        }
    }

    /// The shown elements that fit, as positions for `element` and `target_point`.
    pub fn matching(&self, wanted: &Wanted) -> Vec<usize> {
        (0..self.0.len())
            .filter(|&position| wanted.fits(&self.0[position]))
            .collect()
    }

    pub fn shows_one_of(&self, wanted: &[Wanted]) -> bool {
        wanted
            .iter()
            .any(|wanted| !self.matching(wanted).is_empty())
    }

    pub fn element(&self, position: usize) -> &Element {
        &self.0[position]
    }

    /// The element's center, or why the input there wouldn't reach it or do anything. A tester can't click what isn't
    /// visible.
    pub fn target_point(
        &self,
        position: usize,
        aim: Aim,
    ) -> std::result::Result<(f64, f64), String> {
        let element = &self.0[position];
        if element.is(Flag::Offscreen) {
            return Err(
                "it is scrolled or cut off, so its center isn't visible. Use `scroll` or `resize` first".into(),
            );
        }
        let center = element.frame.ok_or("it isn't shown")?.center();
        let order = self.window_order(position);
        for (other, overlay) in self.0.iter().enumerate() {
            let related = other == position
                || element.ancestors.contains(&other)
                || overlay.ancestors.contains(&position);
            let covers = overlay.has_role(OVERLAYS);
            if related || !(covers || overlay.order.is_some()) {
                continue;
            }
            // The roles decide within one window and when the driver can't tell the order.
            let places = self.window_order(other).zip(order);
            let is_above = match places.map(|(other, own)| other.cmp(&own)) {
                Some(Ordering::Less) => true,
                Some(Ordering::Greater) => false,
                _ => covers,
            };
            if !is_above {
                continue;
            }
            if overlay.contains(center) {
                return Err(format!(
                    "{overlay} covers it. Use --at if you want to hit what is on top"
                ));
            }
            // An open sheet blocks its whole window, also beside the sheet. The window ignores such a click.
            if overlay.role == "Sheet"
                && overlay.frame.is_some()
                && self.host(other) == self.host(position)
            {
                return Err(format!("its window waits for {overlay} to close"));
            }
        }
        // Last, because --at would hit something else at an element that is also covered or out of sight.
        // The text inside a disabled button doesn't say that it is disabled.
        let mut path = element.ancestors.iter().chain([&position]);
        if aim == Aim::Click && path.any(|&position| self.0[position].is(Flag::Disabled)) {
            return Err("it is disabled. Click with --at if you want to try it anyway".into());
        }
        Ok(center)
    }

    /// The place of an element's window among the windows of the app. An open menu lies above all of them.
    fn window_order(&self, position: usize) -> Option<i64> {
        let path = self.0[position].ancestors.iter().chain([&position]);
        path.rev()
            .map(|&position| &self.0[position])
            .find_map(|element| match element.role.as_str() {
                "Menu" => Some(-1),
                _ => element.order,
            })
    }

    /// The window, sheet, menu, popover or dialog that an element lies in.
    fn host(&self, position: usize) -> Option<usize> {
        let is_host = |&&ancestor: &&usize| {
            let ancestor = &self.0[ancestor];
            ancestor.role == "Window" || ancestor.has_role(OVERLAYS)
        };
        self.0[position]
            .ancestors
            .iter()
            .rev()
            .find(is_host)
            .copied()
    }

    pub fn elements(&self) -> impl Iterator<Item = &Element> {
        self.0.iter()
    }

    /// The tree as indented text. Without `everything`, it leaves out what isn't shown and nameless containers.
    pub fn lines(&self, everything: bool, grep: Option<&str>) -> Vec<String> {
        let mut printed = vec![false; self.0.len()];
        let mut lines = Vec::new();
        for (position, element) in self.0.iter().enumerate() {
            let nameless = element.has_role(CONTAINERS)
                && element.names().next().is_none()
                && element.id.is_empty()
                && element.flags.is_empty();
            if !everything && (element.is(Flag::Hidden) || nameless) {
                continue;
            }
            printed[position] = true;
            let depth = element
                .ancestors
                .iter()
                .filter(|&&ancestor| printed[ancestor])
                .count();
            let text = element.to_string();
            if grep.is_none_or(|part| text.to_lowercase().contains(&part.to_lowercase())) {
                lines.push(format!("{}{text}", "  ".repeat(depth)));
            }
        }
        lines
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn screen(tree: Value) -> Screen {
        Screen::new(serde_json::from_value(tree).unwrap())
    }

    fn position(screen: &Screen, name: &str) -> usize {
        screen.matching(&Wanted {
            name: vec![name.into()],
            ..Wanted::default()
        })[0]
    }

    fn problem(screen: &Screen, name: &str) -> Option<String> {
        screen
            .target_point(position(screen, name), Aim::Click)
            .err()
    }

    fn roles(screen: &Screen, wanted: &Wanted) -> Vec<String> {
        screen
            .matching(wanted)
            .into_iter()
            .map(|found| screen.element(found).role.clone())
            .collect()
    }

    #[test]
    fn an_element_below_the_visible_part_of_its_scroll_view_is_offscreen() {
        let screen = screen(
            json!({"role": "Window", "frame": [0, 0, 100, 100], "children": [
            {"role": "ScrollView", "frame": [0, 0, 100, 50], "children": [
                {"role": "Button", "label": "shown", "frame": [0, 40, 10, 8]},
                {"role": "Button", "label": "below", "frame": [0, 60, 10, 10]}]}]}),
        );
        assert_eq!(screen.element(position(&screen, "shown")).flags, []);
        assert_eq!(
            screen.element(position(&screen, "below")).flags,
            [Flag::Offscreen]
        );
        assert_eq!(problem(&screen, "shown"), None);
        assert!(
            problem(&screen, "below")
                .unwrap()
                .contains("scrolled or cut off")
        );
    }

    #[test]
    fn a_menu_or_popover_may_reach_out_of_its_window_but_still_clips_its_own_lists() {
        for role in ["Menu", "Popover", "Sheet"] {
            let screen = screen(
                json!({"role": "Window", "frame": [0, 0, 50, 50], "children": [
                {"role": role, "label": "overlay", "frame": [40, 40, 100, 100], "children": [
                    {"role": "Button", "label": "outside", "frame": [100, 100, 10, 10]},
                    {"role": "ScrollView", "frame": [40, 40, 50, 50], "children": [
                        {"role": "Button", "label": "below", "frame": [40, 95, 10, 10]}]}]}]}),
            );
            assert_eq!(problem(&screen, "outside"), None, "{role}");
            assert_eq!(screen.element(position(&screen, "overlay")).flags, []);
            assert!(problem(&screen, "below").is_some(), "{role}");
        }
    }

    #[test]
    fn an_element_that_reaches_out_of_a_plain_group_is_visible() {
        let screen = screen(
            json!({"role": "Window", "frame": [0, 0, 100, 100], "children": [
            {"role": "Group", "frame": [0, 0, 10, 10], "children": [
                {"role": "Button", "label": "outside", "frame": [50, 50, 10, 10]}]}]}),
        );
        let button = position(&screen, "outside");
        assert_eq!(screen.element(button).flags, []);
        assert_eq!(screen.element(button).depth(), 2);
        assert_eq!(problem(&screen, "outside"), None);
    }

    #[test]
    fn a_frame_contains_its_first_point_but_not_the_one_after_its_last() {
        let frame = Frame(10.0, 20.0, 30.0, 40.0);
        assert_eq!(frame.center(), (25.0, 40.0));
        for (point, inside) in [
            ((10.0, 20.0), true),
            ((39.9, 59.9), true),
            ((40.0, 30.0), false),
            ((20.0, 60.0), false),
            ((9.9, 30.0), false),
            ((20.0, 19.9), false),
        ] {
            assert_eq!(frame.contains(point), inside, "{point:?}");
        }
    }

    #[test]
    fn a_name_matches_the_label_the_title_and_the_value() {
        let screen = screen(
            json!({"role": "Window", "frame": [0, 0, 9, 9], "children": [
            {"role": "StaticText", "value": "Review", "frame": [0, 0, 9, 9]},
            {"role": "Button", "label": "Review", "frame": [0, 0, 9, 9]},
            {"role": "MenuItem", "title": "Review", "frame": [0, 0, 9, 9]},
            {"role": "Link", "label": "Review notes", "frame": [0, 0, 9, 9]}]}),
        );
        let named = |name: &[&str]| Wanted {
            name: name.iter().map(ToString::to_string).collect(),
            ..Wanted::default()
        };
        assert_eq!(
            roles(&screen, &named(&["Review"])),
            ["StaticText", "Button", "MenuItem"]
        );
        assert_eq!(
            roles(&screen, &named(&["Review notes", "nothing"])),
            ["Link"]
        );
        assert_eq!(
            roles(
                &screen,
                &Wanted {
                    contains: Some("Review".into()),
                    ..Wanted::default()
                }
            )
            .len(),
            4
        );
        assert_eq!(
            roles(
                &screen,
                &Wanted {
                    value: Some("Review".into()),
                    ..Wanted::default()
                }
            ),
            ["StaticText"]
        );
    }

    #[test]
    fn every_option_must_match_and_closed_menus_never_do() {
        let screen = screen(
            json!({"role": "Window", "frame": [0, 0, 9, 9], "children": [
            {"role": "Button", "id": "save.now", "disabled": true, "frame": [0, 0, 9, 9]},
            {"role": "Cell", "id": "save.now", "frame": [0, 0, 9, 9]},
            {"role": "MenuItem", "id": "save.now"}]}),
        );
        let wanted = Wanted {
            id: Some("save.now".into()),
            ..Wanted::default()
        };
        assert_eq!(roles(&screen, &wanted), ["Button", "Cell"]);
        assert_eq!(
            roles(
                &screen,
                &Wanted {
                    flag: Some(Flag::Disabled),
                    ..wanted.clone()
                }
            ),
            ["Button"]
        );
        assert_eq!(
            roles(
                &screen,
                &Wanted {
                    role: Some("cell".into()),
                    ..wanted
                }
            ),
            ["Cell"]
        );
        let prefix = |text: &str| {
            [Wanted {
                id_prefix: Some(text.into()),
                ..Wanted::default()
            }]
        };
        assert!(screen.shows_one_of(&prefix("save.")));
        assert!(!screen.shows_one_of(&prefix("now")));
    }

    #[test]
    fn a_sheet_blocks_its_window_also_beside_the_sheet_but_not_itself_or_another_window() {
        let screen = screen(json!({"role": "Application", "children": [
            {"role": "Window", "frame": [0, 0, 100, 100], "children": [
                {"role": "Button", "label": "below", "frame": [40, 40, 10, 10]},
                {"role": "Button", "label": "beside", "frame": [0, 0, 10, 10]},
                {"role": "Popover", "frame": [0, 80, 20, 20], "children": [
                    {"role": "Button", "label": "popover", "frame": [0, 85, 10, 10]}]},
                {"role": "Sheet", "frame": [20, 20, 60, 60], "children": [
                    {"role": "Button", "label": "inside", "frame": [50, 50, 10, 10]}]}]},
            {"role": "Window", "frame": [200, 0, 100, 100], "children": [
                {"role": "Button", "label": "elsewhere", "frame": [210, 0, 10, 10]}]}]}));
        assert!(problem(&screen, "below").unwrap().contains("covers it"));
        assert!(
            problem(&screen, "beside")
                .unwrap()
                .contains("waits for Sheet")
        );
        for reachable in ["popover", "inside", "elsewhere"] {
            assert_eq!(problem(&screen, reachable), None, "{reachable}");
        }
    }

    #[test]
    fn a_sheet_that_is_not_shown_and_a_dialog_beside_an_element_block_nothing() {
        let screen = screen(
            json!({"role": "Window", "label": "window", "frame": [0, 0, 100, 100], "children": [
            {"role": "Button", "label": "button", "frame": [0, 0, 10, 10]},
            {"role": "Sheet"},
            {"role": "Dialog", "frame": [40, 40, 20, 20]}]}),
        );
        assert_eq!(problem(&screen, "button"), None);
        // The dialog is a part of the window, so a click on the window may hit it.
        assert_eq!(problem(&screen, "window"), None);
    }

    #[test]
    fn only_a_window_in_front_covers_an_element_and_never_an_open_menu() {
        let screen = screen(json!({"role": "Application", "children": [
            {"role": "Window", "label": "back", "order": 1, "frame": [0, 0, 100, 100], "children": [
                {"role": "Button", "label": "covered", "frame": [50, 0, 10, 10]},
                {"role": "Button", "label": "beside", "frame": [0, 0, 10, 10]},
                {"role": "Popover", "frame": [90, 40, 30, 20]},
                {"role": "Menu", "frame": [50, 70, 50, 50], "children": [
                    {"role": "MenuItem", "label": "item", "frame": [50, 80, 50, 10]}]}]},
            {"role": "Window", "label": "front", "order": 0, "frame": [50, 0, 100, 100], "children": [
                {"role": "Button", "label": "on top", "frame": [100, 40, 10, 10]},
                {"role": "Button", "label": "below the menu", "frame": [80, 80, 10, 10]},
                {"role": "Button", "label": "below the hint", "frame": [120, 80, 10, 10]},
                {"role": "Popover", "label": "hint", "frame": [115, 75, 20, 20]}]},
            {"role": "Dialog", "label": "last", "order": 2, "frame": [0, 0, 200, 100]},
            {"role": "Window", "label": "unknown", "frame": [0, 0, 200, 100]}]}));
        for (name, above) in [
            ("covered", "Window \"front\" "),
            ("below the menu", "Menu "),
            ("below the hint", "Popover \"hint\" "),
        ] {
            let problem = problem(&screen, name).unwrap();
            assert!(problem.starts_with(above), "{name}: {problem}");
        }
        for reachable in ["beside", "item", "on top", "front"] {
            assert_eq!(problem(&screen, reachable), None, "{reachable}");
        }
    }

    #[test]
    fn the_text_inside_a_disabled_button_takes_no_click() {
        let screen = screen(
            json!({"role": "Button", "disabled": true, "frame": [0, 0, 20, 20], "children": [
            {"role": "StaticText", "label": "save", "frame": [0, 0, 10, 10]}]}),
        );
        assert!(problem(&screen, "save").unwrap().contains("is disabled"));
    }

    #[test]
    fn a_covered_element_that_is_also_disabled_gets_no_advice_to_click_its_point() {
        let screen = screen(
            json!({"role": "Window", "frame": [0, 0, 100, 100], "children": [
            {"role": "Button", "label": "save", "disabled": true, "frame": [0, 0, 10, 10]},
            {"role": "Popover", "frame": [0, 0, 20, 20]}]}),
        );
        assert!(problem(&screen, "save").unwrap().contains("covers it"));
    }

    #[test]
    fn the_tree_leaves_out_nameless_containers_and_closed_menus() {
        let screen = screen(
            json!({"role": "Window", "title": "Notes", "frame": [0, 0, 10, 10], "children": [
            {"role": "Group", "frame": [0, 0, 10, 10], "children": [
                {"role": "Button", "label": "Start", "frame": [0, 0, 10, 10]}]},
            {"role": "Group", "id": "named", "frame": [0, 0, 10, 10]},
            {"role": "Group", "label": "Labelled", "frame": [0, 0, 10, 10]},
            {"role": "Group", "selected": true, "frame": [0, 0, 10, 10]},
            {"role": "MenuItem", "title": "Quit"}]}),
        );
        assert_eq!(
            screen.lines(false, None),
            [
                "Window \"Notes\" @0,0 10x10",
                "  Button \"Start\" @0,0 10x10",
                "  Group #named @0,0 10x10",
                "  Group \"Labelled\" @0,0 10x10",
                "  Group [selected] @0,0 10x10",
            ]
        );
        assert_eq!(screen.lines(true, None).len(), 7);
        assert_eq!(
            screen.lines(true, None)[2],
            "    Button \"Start\" @0,0 10x10"
        );
        assert_eq!(
            screen.lines(false, Some("sTart")),
            ["  Button \"Start\" @0,0 10x10"]
        );
    }

    #[test]
    fn an_element_prints_everything_that_tells_it_apart() {
        let text = |fields: Value| {
            let mut tree = json!({"role": "TextField", "frame": [1.4, 2.6, 30, 40]});
            tree.as_object_mut()
                .unwrap()
                .extend(fields.as_object().unwrap().clone());
            screen(tree).element(0).to_string()
        };
        assert_eq!(
            text(
                json!({"id": "name", "label": "Name", "value": "", "placeholder": "New", "focused": true,
                        "disabled": true})
            ),
            "TextField \"Name\" #name value=\"\" placeholder=\"New\" [focused, disabled] @1,3 30x40"
        );
        assert_eq!(
            text(json!({"title": "Same", "value": "Same"})),
            "TextField \"Same\" @1,3 30x40"
        );
        assert_eq!(
            text(json!({"value": "text", "placeholder": "New"})),
            "TextField value=\"text\" @1,3 30x40"
        );
        assert_eq!(text(json!({"placeholder": ""})), "TextField @1,3 30x40");
    }
}
