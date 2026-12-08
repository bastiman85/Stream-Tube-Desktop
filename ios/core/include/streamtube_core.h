// C interface of streamtube-ios-core (ios/core/src/lib.rs).
// Each function returns a JSON string {"ok": ...} or {"error": "..."}
// that the caller frees with st_free.
#pragma once

char *st_search(const char *query);
char *st_playback(const char *video_id);
void st_free(char *s);
char *st_watch(const char *video_id);
