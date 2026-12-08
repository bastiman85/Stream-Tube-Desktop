//! A video's comments and their replies: the desktop app's `innertube::comments` /
//! `parse_comments`, trimmed to what the iOS app shows (no sorting). Signed in (the TV
//! sign-in's access token on the WEB client) they carry the account's reactions and the
//! commands to like, dislike, reply and post, as the desktop app's browser session does.

use crate::{continuation, find, text, web_call_as};
use anyhow::{Result, ensure};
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
    /// the account's reaction: "like", "dislike" or "" (signed in only)
    pub reaction: String,
    /// the like count with the account's like in it ("13")
    pub likes_liked: String,
    /// `react`'s commands for each button (signed in only; empty: no such button)
    pub like_actions: Vec<String>,
    pub unlike_actions: Vec<String>,
    pub dislike_actions: Vec<String>,
    pub undislike_actions: Vec<String>,
    /// what a reply to it is posted with (signed in only)
    pub reply_params: Option<String>,
}

#[derive(Serialize, Debug, Clone, Default)]
pub struct CommentPage {
    /// "1,234" (only on a video's first page)
    pub count: String,
    pub comments: Vec<Comment>,
    pub continuation: Option<String>,
    /// what a new comment is posted with (signed in, on a video's first page)
    pub create_params: Option<String>,
}

/// A page of comments, or of a comment's replies; as the account with its access token.
pub fn comments(token: &str, access_token: Option<&str>) -> Result<CommentPage> {
    Ok(parse(&web_call_as(access_token, "next", json!({ "continuation": token }))?))
}

/// Likes, dislikes or takes back a reaction: one of a comment's `*_actions`.
pub fn react(access_token: &str, actions: &[String]) -> Result<()> {
    ensure!(!actions.is_empty(), "This comment can't be rated");
    let r = web_call_as(Some(access_token), "comment/perform_comment_action", json!({ "actions": actions }))?;
    ensure!(r.get("error").is_none(), "YouTube refused the reaction");
    Ok(())
}

/// Posts a comment (a page's `create_params`) or a reply (a comment's `reply_params`;
/// the desktop app's `post_comment` / `post_reply`): the new comment, when YouTube's
/// answer has it.
pub fn post(access_token: &str, params: &str, text: &str, reply: bool) -> Result<CommentPage> {
    let text = text.trim();
    ensure!(!text.is_empty(), "Enter a comment first");
    let create = || web_call_as(Some(access_token), "comment/create_comment", json!({ "createCommentParams": params, "commentText": text }));
    let r = if reply {
        // youtube.com's reply box sends createReplyParams to create_comment_reply; older
        // params (createCommentParams) still go to create_comment
        match web_call_as(Some(access_token), "comment/create_comment_reply", json!({ "createReplyParams": params, "commentText": text })) {
            Ok(r) if r.get("error").is_none() => r,
            _ => create()?,
        }
    } else {
        create()?
    };
    ensure!(r.get("error").is_none(), "YouTube refused the comment");
    Ok(parse(&r))
}

/// A reaction button's commands (`performCommentActionEndpoint`).
fn actions(node: Option<&Value>) -> Vec<String> {
    let Some(e) = node.and_then(|n| find(n, "performCommentActionEndpoint")) else { return Vec::new() };
    if let Some(list) = e.get("actions").and_then(Value::as_array) {
        return list.iter().filter_map(Value::as_str).map(str::to_owned).collect();
    }
    e.get("action").and_then(Value::as_str).map(str::to_owned).into_iter().collect()
}

/// The reply button's params: `createReplyParams`, else an older `createCommentParams`.
fn reply_params(node: &Value) -> Option<String> {
    find(node, "createCommentReplyEndpoint")
        .and_then(|e| e.get("createReplyParams"))
        .or_else(|| find(node, "createCommentEndpoint").and_then(|e| e.get("createCommentParams")))
        .and_then(Value::as_str)
        .filter(|p| !p.is_empty())
        .map(str::to_owned)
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
    // a posted comment or reply
    for a in r.get("actions").and_then(Value::as_array).into_iter().flatten() {
        for k in ["createCommentAction", "createCommentReplyAction"] {
            if let Some(c) = a.pointer(&format!("/{k}/contents")) {
                items.push(c);
            }
        }
    }
    for it in items {
        if let Some(h) = it.get("commentsHeaderRenderer") {
            page.count = text(h.get("countText")).split_whitespace().next().unwrap_or_default().to_string();
            page.create_params = h
                .get("createRenderer")
                .and_then(|c| find(c, "createCommentEndpoint"))
                .and_then(|e| e.get("createCommentParams"))
                .and_then(Value::as_str)
                .filter(|p| !p.is_empty())
                .map(str::to_owned);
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
                let surface = entity("toolbarSurfaceKey").and_then(|e| e.get("engagementToolbarSurfaceEntityPayload"));
                let command = |k: &str| actions(surface.and_then(|s| s.get(k)));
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
                    reaction: match state.and_then(|s| s.get("likeState")).and_then(Value::as_str) {
                        Some("TOOLBAR_LIKE_STATE_LIKED") => "like",
                        Some("TOOLBAR_LIKE_STATE_DISLIKED") => "dislike",
                        _ => "",
                    }
                    .to_string(),
                    likes_liked: s(p, "/toolbar/likeCountLiked"),
                    like_actions: command("likeCommand"),
                    unlike_actions: command("unlikeCommand"),
                    dislike_actions: command("dislikeCommand"),
                    undislike_actions: command("undislikeCommand"),
                    reply_params: surface.and_then(|s| s.get("replyCommand")).and_then(reply_params),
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
                is_creator: true, is_pinned: true, hearted: true, ..Default::default()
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

    #[test]
    fn reads_the_accounts_reaction_and_commands() {
        let r = json!({
            "onResponseReceivedEndpoints": [{ "reloadContinuationItemsCommand": { "continuationItems": [
                { "commentsHeaderRenderer": { "createRenderer": { "commentSimpleboxRenderer": { "submitButton": { "buttonRenderer": {
                    "serviceEndpoint": { "createCommentEndpoint": { "createCommentParams": "new-comment" } } } } } } } },
                { "commentThreadRenderer": { "commentViewModel": { "commentViewModel": {
                    "commentKey": "c1", "toolbarStateKey": "s1", "toolbarSurfaceKey": "t1" } } } }
            ] } }],
            "frameworkUpdates": { "entityBatchUpdate": { "mutations": [
                { "entityKey": "c1", "payload": { "commentEntityPayload": {
                    "properties": { "commentId": "id1", "content": { "content": "Hi" } },
                    "author": { "displayName": "@ada" },
                    "toolbar": { "likeCountNotliked": "12", "likeCountLiked": "13" }
                } } },
                { "entityKey": "s1", "payload": { "engagementToolbarStateEntityPayload": { "likeState": "TOOLBAR_LIKE_STATE_LIKED" } } },
                { "entityKey": "t1", "payload": { "engagementToolbarSurfaceEntityPayload": {
                    "likeCommand": { "innertubeCommand": { "performCommentActionEndpoint": { "action": "like" } } },
                    "unlikeCommand": { "innertubeCommand": { "performCommentActionEndpoint": { "actions": ["unlike", "x"] } } },
                    "dislikeCommand": { "innertubeCommand": { "performCommentActionEndpoint": { "action": "dislike" } } },
                    "replyCommand": { "innertubeCommand": { "showDialogCommand": { "panelLoadingStrategy": { "inlineContent": {
                        "dialogViewModel": { "createCommentReplyEndpoint": { "createReplyParams": "reply-1" } } } } } } }
                } } }
            ] } }
        });
        let page = parse(&r);
        assert_eq!(page.create_params.as_deref(), Some("new-comment"));
        let c = &page.comments[0];
        assert_eq!((c.reaction.as_str(), c.likes.as_str(), c.likes_liked.as_str()), ("like", "12", "13"));
        assert_eq!((c.like_actions.clone(), c.unlike_actions.clone()), (vec!["like".to_string()], vec!["unlike".to_string(), "x".into()]));
        assert_eq!((c.dislike_actions.len(), c.undislike_actions.len()), (1, 0));
        assert_eq!(c.reply_params.as_deref(), Some("reply-1"));

        // the answer to a posted comment carries it
        let posted = parse(&json!({
            "actions": [{ "createCommentAction": { "contents": { "commentThreadRenderer": {
                "commentViewModel": { "commentViewModel": { "commentKey": "c1" } } } } } }],
            "frameworkUpdates": r["frameworkUpdates"].clone()
        }));
        assert_eq!(posted.comments.len(), 1);
        assert_eq!(posted.comments[0].text, "Hi");
    }
}
