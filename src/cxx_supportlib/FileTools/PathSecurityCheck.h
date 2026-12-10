/*
 *  Phusion Passenger - https://www.phusionpassenger.com/
 *  Copyright (c) 2018-2026 Asynchronous B.V.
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
#ifndef _PASSENGER_FILE_TOOLS_PATH_SECURITY_CHECK_H_
#define _PASSENGER_FILE_TOOLS_PATH_SECURITY_CHECK_H_

#include <sys/types.h>
#include <vector>
#include <string>
#include <StaticString.h>
#include <SystemTools/UserDatabase.h>

namespace Passenger {

using namespace std;


typedef bool (*TrustedGroupLookupFunc)(const StaticString &name, OsGroup &result);

/**
 * Returns the groups that may have write access to directories that a root
 * process relies on: root (gid 0), and wheel, adm and syslog if they exist.
 * These are system groups that only administrators are in. Trusting them keeps
 * common system directories usable, such as Ubuntu's /var/log, which is owned
 * by group syslog and writable by it.
 *
 * Mirrors `ConfigUtils.trusted_system_gids` in Passenger Standalone.
 *
 * `lookupGroup` exists so that tests can simulate lookup errors.
 *
 * @throws SystemException
 */
vector<gid_t> getTrustedSystemGroups(
	TrustedGroupLookupFunc lookupGroup = lookupSystemGroupByName);

/**
 * Checks whether the given path is secure for use by a root process.
 * This is done by checking whether the path itself, as well as any of the
 * parent directories, can only be written to by root or by one of the
 * getTrustedSystemGroups(). Returns whether the path is deemed secure.
 *
 * If a non-root user can write to any of the directories in the path then that
 * user can cause the root proces to read an arbitrary file. That file can even
 * be one that is not owned by said user, through the use of symlinks.
 *
 * Unlike findDirModifiableByNonRoot(), this treats sticky directories as safe
 * everywhere, because it is meant for directories in which root only creates
 * entries with unpredictable names (such as the instance registry dir).
 *
 * Checking is done according to normal Unix permissions. ACLs and systems like
 * SELinux are not taken into consideration. Also, if this function fails to
 * check a part of the path (e.g. because stat() failed) then this function
 * simply skips that part. Therefore this function does not perform a full check
 * and its result (which *can* be a false positive or a false negative) should be
 * taken with a grain of salt.
 *
 * Error messages that can be used to inform the user which parts of the path
 * are insecure, are outputted into `errors`. This vector becomes non-empty
 * only if result is false.
 *
 * Any errors that occur w.r.t. checking itself (e.g. stat() errors) are
 * outputted into `checkErrors`. This vector may become non-empty no matter
 * the result.
 *
 * @throws SystemException Looking up the trusted groups failed.
 */
bool isPathProbablySecureForRootUse(const StaticString &path,
	vector<string> &errors, vector<string> &checkErrors);

/**
 * Returns a directory through which someone other than the trusted users and
 * groups could make a process that writes to `path` write to a different file
 * instead, or the empty string if there is none. That is possible if they can
 * modify the file's directory or any directory above it: they can then put a
 * symlink in place of the file or of a directory on the way. For example, a
 * root process that writes a log file in a directory owned by an app's user
 * could be made to append to /etc/ld.so.preload.
 *
 * A directory is safe if it is owned by one of `trustedUids`, and is only
 * group-writable if its group is one of `trustedGids`, and is not
 * world-writable. Sticky directories (such as /tmp) only protect entries that
 * others don't own, so they are safe above the parent directory but not as the
 * parent itself: there, others can create the file name first.
 *
 * Directories are checked both as written in `path` and after resolving
 * symlinks. Directories that can't be checked (e.g. because they don't exist)
 * are skipped: a missing directory can only be created through its parent,
 * which is checked. Normal Unix permissions are checked; ACLs are not.
 *
 * Production code uses findDirModifiableByNonRoot(). The trusted users and
 * groups are parameters so that tests can run without root.
 */
string findDirModifiableByOthers(const StaticString &path,
	const vector<uid_t> &trustedUids, const vector<gid_t> &trustedGids);

/**
 * findDirModifiableByOthers() for root and getTrustedSystemGroups(). Mirrors
 * `ConfigUtils.find_dir_modifiable_by_non_root` in Passenger Standalone.
 *
 * @throws SystemException
 */
string findDirModifiableByNonRoot(const StaticString &path);

/**
 * If this process runs as root, throws a SecurityException if a non-root user
 * could redirect writes to `path` (see findDirModifiableByNonRoot()). Call
 * this before a root process opens a log file or PID file by path.
 * `description` names the file in the error message, e.g. "PID file".
 *
 * @throws SecurityException
 * @throws SystemException
 */
void checkPathSafeForRootWrite(const StaticString &path, const StaticString &description);


} // namespace Passenger

#endif /* _PASSENGER_FILE_TOOLS_PATH_SECURITY_CHECK_H_ */
