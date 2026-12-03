/*
 *  Phusion Passenger - https://www.phusionpassenger.com/
 *  Copyright (c) 2026 Asynchronous B.V.
 *
 *  "Passenger", "Phusion Passenger" and "Union Station" are registered
 *  trademarks of Asynchronous B.V.
 *
 *  Permission is hereby granted, free of charge, to any person obtaining a copy
 *  of this software and associated documentation files (the "Software"), to deal
 *  in the Software without restriction, including without limitation the rights
 *  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 *  copies of the Software, and to permit persons to whom the Software is
 *  furnished to do so, subject to the following conditions:
 *
 *  The above copyright notice and this permission notice shall be included in
 *  all copies or substantial portions of the Software.
 *
 *  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 *  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 *  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 *  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 *  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 *  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 *  THE SOFTWARE.
 */
#ifndef _PASSENGER_FILE_TOOLS_PATH_SECURITY_CHECK_C_BINDINGS_H_
#define _PASSENGER_FILE_TOOLS_PATH_SECURITY_CHECK_C_BINDINGS_H_

#ifdef __cplusplus
extern "C" {
#endif


/**
 * C binding for findDirModifiableByNonRoot(). Returns a newly allocated
 * string (free it with free()) naming a directory through which a non-root
 * user could redirect writes to `path`, or NULL if there is none.
 *
 * If the check itself fails, then returns NULL and sets `*error` to a newly
 * allocated error message (free it with free()). Otherwise sets `*error` to
 * NULL.
 */
char *psg_find_dir_modifiable_by_non_root(const char *path, char **error);


#ifdef __cplusplus
}
#endif

#endif /* _PASSENGER_FILE_TOOLS_PATH_SECURITY_CHECK_C_BINDINGS_H_ */
