#ifndef wqgroup_h
#define wqgroup_h

#include <stdlib.h>

// 返回本进程被授予的第一个 App Group ID（来自自身 entitlements），
// 没有则返回 NULL。静态缓冲区，调用方不要 free。
const char *wq_auto_group(void);

#endif
