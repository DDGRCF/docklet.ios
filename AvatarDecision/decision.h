#pragma once

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AvatarEngine AvatarEngine;
AvatarEngine *avatar_open(const char *path);
void avatar_close(AvatarEngine *engine);
const char *avatar_questions(AvatarEngine *engine);
int avatar_choose(AvatarEngine *engine, const char *prompt, int choices);

#ifdef __cplusplus
}
#endif
