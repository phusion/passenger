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

#include <FileTools/PathSecurityCheckCBindings.h>
#include <FileTools/PathSecurityCheck.h>
#include <cstdlib>
#include <cstring>
#include <exception>

using namespace std;
using namespace Passenger;

extern "C" {


char *
psg_find_dir_modifiable_by_non_root(const char *path, char **error) {
	*error = NULL;
	try {
		string result = findDirModifiableByNonRoot(path);
		if (result.empty()) {
			return NULL;
		} else {
			return strdup(result.c_str());
		}
	} catch (const std::exception &e) {
		*error = strdup(e.what());
		return NULL;
	}
}


} // extern "C"
