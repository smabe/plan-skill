#!/bin/bash
# python.sh <python arguments>: start Python for the skills' documented commands
# and for their scripts, which all go through here.
#
# On macOS and Linux this is `python3` with the same arguments, and nothing else.
# On Windows, where Git for Windows' bash runs it, it takes the first of
# `python3`, `python` and `py -3` that runs and is 3.9 or later. Being on PATH
# proves nothing there: Windows can have a placeholder under that name. It also
# turns on UTF-8 mode, because piped output uses the system's code page
# otherwise, and `python3 -I` ignores PYTHONUTF8.
#
# Only what bash has built in is used before Python starts, so this works with
# any PATH that holds a Python. Exit: Python's own; 127 when there is none.

case "$OSTYPE" in
    msys* | cygwin*) ;;
    *) exec python3 "$@" ;;
esac

# A caller can have turned off the path conversion of Git Bash, which the program's
# own path needs.
unset MSYS_NO_PATHCONV MSYS2_ARG_CONV_EXCL

for candidate in python3 python 'py -3'; do
    # The program Python is to run can be on standard input, so the probe must
    # not read it.
    if $candidate -I -c 'import sys; sys.exit(sys.version_info < (3, 9))' </dev/null >/dev/null 2>&1; then
        exec $candidate -X utf8 "$@"
    fi
done
printf 'python.sh: none of python3, python and py -3 runs Python 3.9 or later\n' >&2
exit 127
