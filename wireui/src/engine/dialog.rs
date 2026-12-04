use super::dom::{Document, Node, NodeKey};
use super::host::{self, Engine, EngineRef};

pub struct OpenDialog {
    key: NodeKey,
    opener: Option<NodeKey>,
    opener_id: Option<String>,
    fallback: Option<(Option<NodeKey>, Option<String>)>,
}

pub fn is_dialog(n: &Node) -> bool {
    !n.is_text()
        && n.attr("role").map_or(false, |r| {
            r.eq_ignore_ascii_case("dialog") || r.eq_ignore_ascii_case("alertdialog")
        })
}

pub fn contains(doc: &Document, ancestor: NodeKey, key: NodeKey) -> bool {
    let mut cur = Some(key);
    while let Some(k) = cur {
        if k == ancestor {
            return true;
        }
        cur = doc.arena.get(k).and_then(|n| n.parent);
    }
    false
}

fn attached(doc: &Document, key: NodeKey) -> bool {
    contains(doc, doc.root, key)
}

fn shown(e: &Engine, key: NodeKey) -> bool {
    e.last_rects.get(&key).map_or(false, |r| r.2 > 0.0 && r.3 > 0.0)
}

pub fn active(e: &Engine) -> Option<NodeKey> {
    e.open_dialogs
        .iter()
        .rev()
        .map(|d| d.key)
        .find(|&k| attached(&e.doc, k) && shown(e, k))
}

fn focused(e: &Engine) -> Option<NodeKey> {
    host::focused_element(e)
}

fn autofocus_target(e: &Engine, dialog: NodeKey) -> Option<NodeKey> {
    e.doc.descendants(dialog).into_iter().find(|&k| {
        k != dialog
            && shown(e, k)
            && e.doc
                .arena
                .get(k)
                .map_or(false, |n| n.attr("autofocus").is_some() && host::is_focusable(n))
    })
}

fn find_by_id(e: &Engine, id: &str, within: Option<NodeKey>) -> Option<NodeKey> {
    e.doc
        .descendants(within.unwrap_or(e.doc.root))
        .into_iter()
        .find(|&k| shown(e, k) && e.doc.arena.get(k).and_then(|n| n.attr("id")) == Some(id))
}

fn give_focus(e: &mut Engine, target: NodeKey) {
    let keyboard_ring =
        e.last_input_was_key && e.doc.arena.get(target).map_or(false, |n| !is_dialog(n));
    let all = e.doc.descendants(e.doc.root);
    for k in all {
        if let Some(n) = e.doc.arena.get_mut(k) {
            n.states.focus = k == target;
            if k == target && keyboard_ring {
                if n.attr("keyfocus").is_none() {
                    n.set_attr("keyfocus", "");
                }
            } else if n.attr("keyfocus").is_some() {
                n.remove_attr("keyfocus");
            }
        }
    }
    e.reveal_focus = true;
}

fn restore_target(e: &Engine, closed: &OpenDialog, scope: Option<NodeKey>) -> Option<NodeKey> {
    let usable = |k: NodeKey| {
        attached(&e.doc, k)
            && shown(e, k)
            && scope.map_or(true, |s| contains(&e.doc, s, k))
    };
    let find = |opener: Option<NodeKey>, id: Option<&str>| {
        opener
            .filter(|&k| usable(k))
            .or_else(|| id.and_then(|id| find_by_id(e, id, scope)))
    };
    find(closed.opener, closed.opener_id.as_deref()).or_else(|| {
        closed
            .fallback
            .as_ref()
            .and_then(|(k, id)| find(*k, id.as_deref()))
    })
}

pub fn sync(engine: &EngineRef) -> bool {
    let changed = {
        let mut e = engine.borrow_mut();
        let now = focused(&e);
        let key = (super::dom::layout_epoch(), now);
        if !e.reveal_focus && e.dialog_sync_key == Some(key) {
            return false;
        }
        let live: Vec<NodeKey> = e
            .doc
            .arena
            .iter()
            .filter(|(_, n)| is_dialog(n))
            .map(|(k, _)| k)
            .filter(|&k| attached(&e.doc, k) && shown(&e, k))
            .collect();

        let mut closed = Vec::new();
        let mut kept = Vec::new();
        for d in std::mem::take(&mut e.open_dialogs) {
            if live.contains(&d.key) {
                kept.push(d);
            } else {
                closed.push(d);
            }
        }
        e.open_dialogs = kept;

        let mut fresh: Vec<NodeKey> = live
            .into_iter()
            .filter(|k| !e.open_dialogs.iter().any(|d| d.key == *k))
            .collect();
        if fresh.len() > 1 {
            let order = e.doc.descendants(e.doc.root);
            fresh.sort_by_key(|k| order.iter().position(|o| o == k));
        }
        let seen = e.focus_seen;
        for k in fresh {
            let opener = [now, seen]
                .into_iter()
                .flatten()
                .find(|&f| attached(&e.doc, f) && !contains(&e.doc, k, f));
            let opener_id = match opener {
                Some(o) => e
                    .doc
                    .arena
                    .get(o)
                    .and_then(|n| n.attr("id"))
                    .filter(|id| !id.is_empty())
                    .map(|id| id.to_string()),
                None => e
                    .focus_seen_id
                    .clone()
                    .filter(|id| find_by_id(&e, id, Some(k)).is_none()),
            };
            let inherited = closed
                .iter()
                .rev()
                .find(|c| c.opener.is_some() || c.opener_id.is_some())
                .map(|c| (c.opener, c.opener_id.clone()));
            let (opener, opener_id, fallback) = match (opener, &opener_id) {
                (None, None) => {
                    let (o, id) = inherited.unwrap_or((None, None));
                    (o, id, None)
                }
                _ => (opener, opener_id, inherited),
            };
            e.open_dialogs.push(OpenDialog { key: k, opener, opener_id, fallback });
        }

        let scope = active(&e);
        let mut changed = false;
        if !closed.is_empty() {
            let lost = now.map_or(true, |f| {
                closed.iter().any(|c| contains(&e.doc, c.key, f))
                    || scope.map_or(false, |s| !contains(&e.doc, s, f))
            });
            if lost {
                if let Some(t) = closed.iter().rev().find_map(|c| restore_target(&e, c, scope)) {
                    give_focus(&mut e, t);
                    changed = true;
                }
            }
        }
        if let Some(s) = scope {
            let cur = focused(&e);
            let outside = cur.map_or(true, |f| !contains(&e.doc, s, f));
            if outside || cur == Some(s) {
                let target = autofocus_target(&e, s).or(if outside { Some(s) } else { None });
                if let Some(t) = target.filter(|&t| cur != Some(t)) {
                    give_focus(&mut e, t);
                    changed = true;
                }
            }
        }
        changed
    };

    let reveal = {
        let mut e = engine.borrow_mut();
        std::mem::take(&mut e.reveal_focus)
    };
    let mut scrolled = false;
    if reveal {
        let target = focused(&engine.borrow());
        if let Some(t) = target {
            scrolled = host::scroll_into_view(engine, t);
        }
    }
    let mut e = engine.borrow_mut();
    let now = focused(&e);
    if now != e.focus_seen {
        e.focus_seen_id = now
            .and_then(|k| e.doc.arena.get(k))
            .and_then(|n| n.attr("id"))
            .filter(|id| !id.is_empty())
            .map(|id| id.to_string());
    }
    e.focus_seen = now;
    e.dialog_sync_key = Some((super::dom::layout_epoch(), now));
    changed || scrolled
}
