//! Keys as the user writes them, such as `cmd+shift+a`.

use serde::Serialize;

use crate::{Failure, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Modifier {
    Cmd,
    Ctrl,
    Alt,
    Shift,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Key {
    /// One character, or the name of a key such as `return`.
    pub key: String,
    pub modifiers: Vec<Modifier>,
}

impl Key {
    /// A plus sign alone, or after a modifier as in `cmd++`, is the plus key.
    pub fn parse(text: &str) -> Result<Self> {
        let (names, key) = match text.strip_suffix('+') {
            Some(rest) => (rest.strip_suffix('+').unwrap_or(rest), "+"),
            None => text.rsplit_once('+').unwrap_or(("", text)),
        };
        if key.is_empty() {
            return Err(Failure::Failed(
                "A key needs a name, such as a or return.".into(),
            ));
        }
        let mut modifiers = modifiers(names)?;
        modifiers.sort();
        modifiers.dedup();
        let key = if key.chars().count() == 1 {
            key.into()
        } else {
            key.to_lowercase()
        };
        Ok(Self { key, modifiers })
    }

    pub fn holds(&self, wanted: &[Modifier]) -> bool {
        wanted
            .iter()
            .all(|modifier| self.modifiers.contains(modifier))
    }

    /// Whether both press the same keys. A letter counts the same in either case.
    pub fn same_as(&self, other: &Self) -> bool {
        let name = |key: &Self| match key.key.as_str() {
            " " => "space".into(),
            name => name.to_lowercase(),
        };
        name(self) == name(other) && self.modifiers == other.modifiers
    }
}

/// Names joined by plus signs, such as `cmd+shift`.
pub fn modifiers(names: &str) -> Result<Vec<Modifier>> {
    names
        .split('+')
        .filter(|name| !name.is_empty())
        .map(|name| match name.to_lowercase().as_str() {
            "cmd" | "command" => Ok(Modifier::Cmd),
            "ctrl" | "control" => Ok(Modifier::Ctrl),
            "alt" | "opt" | "option" => Ok(Modifier::Alt),
            "shift" => Ok(Modifier::Shift),
            _ => Err(Failure::Failed(format!(
                "Unknown modifier {name:?}. Use cmd, ctrl, alt or shift."
            ))),
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::Modifier::{Alt, Cmd, Ctrl, Shift};
    use super::*;

    #[test]
    fn keys_split_into_modifiers_and_the_key() {
        for (text, modifiers, key) in [
            ("a", vec![], "a"),
            ("A", vec![], "A"),
            ("Return", vec![], "return"),
            ("ctrl+Option+shift+Space", vec![Ctrl, Alt, Shift], "space"),
            ("command+control+opt+x", vec![Cmd, Ctrl, Alt], "x"),
            ("+", vec![], "+"),
            ("cmd++", vec![Cmd], "+"),
            ("cmd+[", vec![Cmd], "["),
        ] {
            assert_eq!(
                Key::parse(text),
                Ok(Key {
                    key: key.into(),
                    modifiers
                }),
                "{text}"
            );
        }
    }

    #[test]
    fn an_unknown_modifier_and_an_empty_key_are_refused() {
        assert!(Key::parse("hyper+a").is_err());
        assert!(Key::parse("").is_err());
    }

    #[test]
    fn a_key_is_the_same_whatever_the_order_of_its_modifiers_and_the_case_of_its_name() {
        let same = |one: &str, other: &str| {
            Key::parse(one)
                .unwrap()
                .same_as(&Key::parse(other).unwrap())
        };
        assert!(same("ctrl+alt+t", "alt+ctrl+T"));
        assert!(same("ctrl+alt+space", "ctrl+alt+ "));
        assert!(!same("ctrl+alt+t", "ctrl+alt+shift+t"));
        assert!(!same("ctrl+alt+t", "ctrl+alt+u"));
    }

    #[test]
    fn a_key_holds_modifiers_when_it_has_each_of_them() {
        let key = Key::parse("ctrl+alt+shift+t").unwrap();
        assert!(key.holds(&[Ctrl, Alt]));
        assert!(!key.holds(&[Ctrl, Cmd]));
    }
}
