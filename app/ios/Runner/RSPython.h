// A small C bridge to the embedded Python interpreter, so Swift does not have to deal with
// CPython's variadic and configuration APIs. Strings in and out are UTF-8 JSON.
#ifndef RSPython_h
#define RSPython_h

/// Starts the interpreter once. `home` is the bundle's `python` folder; `paths` are extra
/// module search folders separated by ':'. Returns 0 on success, or -1 and sets `*error`
/// (free it with rs_python_free).
int rs_python_start(const char *home, const char *paths, char **error);

/// Calls `module.function(arg)` with the GIL held and returns its string result (free it with
/// rs_python_free), or NULL with `*error` set. Safe to call from any thread after start.
char *rs_python_call(const char *module, const char *function, const char *arg, char **error);

void rs_python_free(char *pointer);

#endif
