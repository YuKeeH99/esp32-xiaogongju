#include <stdbool.h>
bool sj_start(const char *pin);
bool sj_command(const char *json);
char *sj_next(void);
void sj_free(char *event);
