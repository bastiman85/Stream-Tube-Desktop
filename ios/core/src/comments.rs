//! A video's comments and their replies, signed out: the desktop app's
//! `innertube::comments` / `parse_comments`, trimmed to what the iOS app shows (no
//! reactions, replying or sorting yet).

use crate::{continuation, text, web_call};
use anyhow::Result;
use serde::Serialize;
use serde_json::{Value, json};
use std::collections::HashMap;

#[derive(Serialize, Debug, Clone, Default, PartialEq)]
pub struct Comment {
    pub id: String,
    pub author: String,
    pub author_avatar: String,
    pub text: String,
    /// "2 days ago"
    pub published: String,
    /// "1.2K", empty for none
    pub likes: String,
    /// "12", empty for none
    pub reply_count: String,
    /// the replies, for `comments` again
    pub replies_token: Option<String>,
    pub is_creator: bool,
    pub is_pinned: bool,
    /// the creator's heart
    pub hearted: bool,
}

#[derive(Serialize, Debug, Clone, Default)]
pub struct CommentPage {
    /// "1,234" (only on a video's first page)
    pub count: String,
    pub comments: Vec<Comment>,
    pub continuation: Option<String>,
}

/// A page of comments, or of a comment's replies.
pub fn comments(token: &str) -> Result<CommentPage> {
    Ok(parse(&web_call("next", json!({ "continuation": token }))?))
}

fn s(v: &Value, ptr: &str) -> String {
    v.pointer(ptr).and_then(Value::as_str).unwrap_or_default().trim().to_string()
}

fn parse(r: &Value) -> CommentPage {
    let mut page = CommentPage::default();
    // the comments' contents come as entities, keyed from the items
    let mut entities: HashMap<&str, &Value> = HashMap::new();
    for m in r.pointer("/frameworkUpdates/entityBatchUpdate/mutations").and_then(Value::as_array).into_iter().flatten() {
        if let (Some(key), Some(payload)) = (m.get("entityKey").and_then(Value::as_str), m.get("payload")) {
            entities.insert(key, payload);
        }
    }
    let mut items: Vec<&Value> = Vec::new();
    for key in ["onResponseReceivedEndpoints", "onResponseReceivedActions"] {
        for e in r.get(key).and_then(Value::as_array).into_iter().flatten() {
            for k in ["reloadContinuationItemsCommand", "appendContinuationItemsAction"] {
                if let Some(list) = e.pointer(&format!("/{k}/continuationItems")).and_then(Value::as_array) {
                    items.extend(list);
                }
            }
        }
    }
    for it in items {
        if let Some(h) = it.get("commentsHeaderRenderer") {
            page.count = text(h.get("countText")).split_whitespace().next().unwrap_or_default().to_string();
        }
        let (vm, thread) = match (it.get("commentThreadRenderer"), it.get("commentViewModel")) {
            (Some(t), _) => (t.get("commentViewModel").map(|c| c.get("commentViewModel").unwrap_or(c)), Some(t)),
            (None, Some(c)) => (Some(c), None),
            _ => (None, None),
        };
        if let Some(vm) = vm {
            let entity = |k: &str| vm.get(k).and_then(Value::as_str).and_then(|k| entities.get(k).copied());
            if let Some(p) = entity("commentKey").and_then(|p| p.get("commentEntityPayload")) {
                let state = entity("toolbarStateKey").and_then(|e| e.get("engagementToolbarStateEntityPayload"));
                page.comments.push(Comment {
                    id: s(p, "/properties/commentId"),
                    author: s(p, "/author/displayName"),
                    author_avatar: s(p, "/author/avatarThumbnailUrl"),
                    text: s(p, "/properties/content/content"),
                    published: s(p, "/properties/publishedTime"),
                    likes: s(p, "/toolbar/likeCountNotliked"),
                    reply_count: s(p, "/toolbar/replyCount"),
                    replies_token: thread.and_then(|t| t.pointer("/replies/commentRepliesRenderer/contents")).and_then(continuation),
                    is_creator: p.pointer("/author/isCreator").and_then(Value::as_bool).unwrap_or(false),
                    is_pinned: vm.get("pinnedText").is_some(),
                    hearted: state
                        .and_then(|s| s.get("heartState"))
                        .and_then(Value::as_str)
                        .is_some_and(|h| h.contains("HEARTED") && !h.contains("UNHEARTED")),
                });
            }
        }
        if it.get("continuationItemRenderer").is_some() {
            page.continuation = continuation(it);
        }
    }
    page
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_comments_their_replies_and_the_next_page() {
        let r = json!({
            "onResponseReceivedEndpoints": [
                { "reloadContinuationItemsCommand": { "continuationItems": [{ "commentsHeaderRenderer": { "countText": { "runs": [{ "text": "1,234" }, { "text": " Comments" }] } } }] } },
                { "reloadContinuationItemsCommand": { "continuationItems": [
                    { "commentThreadRenderer": {
                        "commentViewModel": { "commentViewModel": { "commentKey": "c1", "toolbarStateKey": "s1", "pinnedText": "Pinned" } },
                        "replies": { "commentRepliesRenderer": { "contents": [{ "continuationItemRenderer": {
                            "continuationEndpoint": { "continuationCommand": { "token": "replies-1" } } } }] } }
                    } },
                    { "commentThreadRenderer": { "commentViewModel": { "commentViewModel": { "commentKey": "c2" } } } },
                    { "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "next-page" } } } }
                ] } }
            ],
            "frameworkUpdates": { "entityBatchUpdate": { "mutations": [
                { "entityKey": "c1", "payload": { "commentEntityPayload": {
                    "properties": { "commentId": "id1", "content": { "content": "First!" }, "publishedTime": "2 days ago" },
                    "author": { "displayName": "@ada", "avatarThumbnailUrl": "https://a/1", "isCreator": true },
                    "toolbar": { "likeCountNotliked": "12 ", "replyCount": "3" }
                } } },
                { "entityKey": "s1", "payload": { "engagementToolbarStateEntityPayload": { "heartState": "TOOLBAR_HEART_STATE_HEARTED" } } },
                { "entityKey": "c2", "payload": { "commentEntityPayload": {
                    "properties": { "commentId": "id2", "content": { "content": "Second" } },
                    "author": { "displayName": "@bob" }, "toolbar": {}
                } } }
            ] } }
        });
        let page = parse(&r);
        assert_eq!(page.count, "1,234");
        assert_eq!(page.continuation.as_deref(), Some("next-page"));
        assert_eq!(page.comments.len(), 2);
        assert_eq!(
            page.comments[0],
            Comment {
                id: "id1".into(), author: "@ada".into(), author_avatar: "https://a/1".into(), text: "First!".into(),
                published: "2 days ago".into(), likes: "12".into(), reply_count: "3".into(), replies_token: Some("replies-1".into()),
                is_creator: true, is_pinned: true, hearted: true,
            }
        );
        let second = &page.comments[1];
        assert_eq!((second.text.as_str(), second.replies_token.as_ref(), second.hearted), ("Second", None, false));

        // a page of replies: bare comment view models and a "Show more replies" button
        let replies = parse(&json!({
            "onResponseReceivedEndpoints": [{ "appendContinuationItemsAction": { "continuationItems": [
                { "commentViewModel": { "commentKey": "c2" } },
                { "continuationItemRenderer": { "button": { "buttonRenderer": { "command": { "continuationCommand": { "token": "more-replies" } } } } } }
            ] } }],
            "frameworkUpdates": r["frameworkUpdates"].clone()
        }));
        assert_eq!(replies.comments.len(), 1);
        assert_eq!(replies.continuation.as_deref(), Some("more-replies"));
    }
}
