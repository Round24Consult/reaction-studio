#include "RSPython.h"

#include <Python/Python.h>
#include <stdlib.h>
#include <string.h>

static int rs_started = 0;

static void rs_set_error(char **error, const char *message) {
  if (error) *error = strdup(message ? message : "Python error");
}

/// Copies the current Python exception's text into *error and clears it.
static void rs_take_exception(char **error) {
  PyObject *exception = PyErr_GetRaisedException();
  if (!exception) {
    rs_set_error(error, "Python call failed");
    return;
  }
  PyObject *text = PyObject_Str(exception);
  const char *message = text ? PyUnicode_AsUTF8(text) : NULL;
  rs_set_error(error, message ? message : "Python call failed");
  Py_XDECREF(text);
  Py_DECREF(exception);
  PyErr_Clear();
}

int rs_python_start(const char *home, const char *paths, char **error) {
  if (rs_started) return 0;

  PyPreConfig preconfig;
  PyPreConfig_InitIsolatedConfig(&preconfig);
  preconfig.utf8_mode = 1;
  PyStatus status = Py_PreInitialize(&preconfig);
  if (PyStatus_Exception(status)) {
    rs_set_error(error, status.err_msg);
    return -1;
  }

  PyConfig config;
  PyConfig_InitIsolatedConfig(&config);
  // Settings the CPython iOS guide asks for.
  config.buffered_stdio = 0;
  config.write_bytecode = 0;
  config.install_signal_handlers = 1;

  status = PyConfig_SetBytesString(&config, &config.home, home);
  if (PyStatus_Exception(status)) goto fail;

  // Python finds the standard library (python/lib/python3.x, installed by the Xcode build
  // phase) from `home`.
  status = Py_InitializeFromConfig(&config);
  if (PyStatus_Exception(status)) goto fail;
  PyConfig_Clear(&config);

  // Put our folders in front of sys.path (an isolated config ignores PYTHONPATH settings).
  if (paths && *paths) {
    PyObject *sys_path = PySys_GetObject("path");  // borrowed
    char *copy = strdup(paths);
    Py_ssize_t index = 0;
    for (char *part = strtok(copy, ":"); part && sys_path; part = strtok(NULL, ":")) {
      PyObject *entry = PyUnicode_DecodeFSDefault(part);
      if (entry) {
        PyList_Insert(sys_path, index++, entry);
        Py_DECREF(entry);
      }
    }
    free(copy);
  }

  // Release the GIL so background threads can take it with PyGILState_Ensure.
  PyEval_SaveThread();
  rs_started = 1;
  return 0;

fail:
  rs_set_error(error, status.err_msg);
  PyConfig_Clear(&config);
  return -1;
}

char *rs_python_call(const char *module_name, const char *function, const char *arg, char **error) {
  if (!rs_started) {
    rs_set_error(error, "Python is not started");
    return NULL;
  }
  PyGILState_STATE gil = PyGILState_Ensure();
  char *result = NULL;

  PyObject *module = PyImport_ImportModule(module_name);
  PyObject *callable = module ? PyObject_GetAttrString(module, function) : NULL;
  PyObject *argument = callable ? PyUnicode_FromString(arg ? arg : "") : NULL;
  PyObject *value = argument ? PyObject_CallOneArg(callable, argument) : NULL;
  if (value) {
    const char *text = PyUnicode_Check(value) ? PyUnicode_AsUTF8(value) : NULL;
    if (text) {
      result = strdup(text);
    } else {
      rs_set_error(error, "Python returned something that is not a string");
    }
  } else {
    rs_take_exception(error);
  }

  Py_XDECREF(value);
  Py_XDECREF(argument);
  Py_XDECREF(callable);
  Py_XDECREF(module);
  PyGILState_Release(gil);
  return result;
}

void rs_python_free(char *pointer) { free(pointer); }
