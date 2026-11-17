// Spec: docs/specs/collections.md
//! The collection a note that becomes ready goes to (R3): the first collection, in the user's order, with a rule the
//! note matches.

use crate::search::fold;

/// R2: a rule of a collection.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Rule {
    /// The note's title holds the text.
    Title(String),
    /// One of the note's people is the text; a text that starts with `@` is a domain one of their addresses ends in.
    Person(String),
}

impl Rule {
    /// R3: whether a note with `title` and `people` matches the rule, ignoring case and `ё`/`е` as search does.
    pub fn matches(&self, title: &str, people: &[String]) -> bool {
        match self {
            Rule::Title(text) => fold(title).contains(&fold(text)),
            Rule::Person(text) => match text.strip_prefix('@') {
                Some(domain) => {
                    let domain = fold(domain);
                    people.iter().any(|person| {
                        fold(person).rsplit_once('@').is_some_and(|(_, at)| {
                            at == domain || at.ends_with(&format!(".{domain}"))
                        })
                    })
                }
                None => people.iter().any(|person| fold(person) == fold(text)),
            },
        }
    }
}

/// R3: the id of the first of `collections`, each its id and rules in the user's order, with a rule the note matches.
pub fn sort_into<'a>(
    collections: &'a [(String, Vec<Rule>)],
    title: &str,
    people: &[String],
) -> Option<&'a str> {
    collections
        .iter()
        .find(|(_, rules)| rules.iter().any(|rule| rule.matches(title, people)))
        .map(|(id, _)| id.as_str())
}
