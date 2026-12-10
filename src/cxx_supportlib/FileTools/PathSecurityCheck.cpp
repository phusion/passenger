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

#include <sys/stat.h>
#include <unistd.h>
#include <grp.h>

#include <cerrno>
#include <algorithm>

#include <FileTools/PathSecurityCheck.h>
#include <FileTools/PathManip.h>
#include <SystemTools/UserDatabase.h>
#include <Exceptions.h>
#include <Utils.h>
#include <StrIntTools/StrIntUtils.h>

namespace Passenger {


template<typename T>
static bool
contains(const vector<T> &items, T item) {
	return std::find(items.begin(), items.end(), item) != items.end();
}

/**
 * Whether a group lookup error may just mean that the group doesn't exist.
 * POSIX says getgrnam_r() reports a missing group by returning 0 and no
 * result, but some systems return one of these errors instead. On glibc this
 * happens, for example, when an NSS source in /etc/nsswitch.conf is
 * unavailable. See the getgrnam_r(3) man page.
 */
static bool
mayMeanGroupNotFound(int code) {
	return code == ENOENT || code == ESRCH || code == EBADF || code == EPERM;
}

vector<gid_t>
getTrustedSystemGroups(TrustedGroupLookupFunc lookupGroup) {
	static const char * const names[] = { "wheel", "adm", "syslog" };
	vector<gid_t> result;
	result.push_back(0);
	for (unsigned int i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		OsGroup group;
		bool found;
		try {
			found = lookupGroup(names[i], group);
		} catch (const SystemException &e) {
			// Skipping a group can only make the security checks stricter,
			// so it is safe to treat an ambiguous error as "not found".
			if (!mayMeanGroupNotFound(e.code())) {
				throw;
			}
			found = false;
		}
		if (found) {
			result.push_back(group.grp.gr_gid);
		}
	}
	return result;
}


static bool
isSinglePathProbablySecureForRootUse(const string &path,
	const vector<gid_t> &trustedGids, vector<string> &errors,
	vector<string> &checkErrors)
{
	struct stat s;
	int ret;

	do {
		ret = stat(path.c_str(), &s);
	} while (ret == -1 && errno == EAGAIN);
	if (ret == -1) {
		int e = errno;
		checkErrors.push_back("Security check skipped on " + path
			+ ": stat() failed: " + strerror(e) + " (errno="
			+ toString(e) + ")");
		return true;
	}

	if (s.st_uid != 0) {
		errors.push_back(path + " is not secure: it can be modified by user "
			+ lookupSystemUsernameByUid(s.st_uid));
		return false;
	}

	if (s.st_mode & S_ISVTX) {
		return true;
	}

	if ((s.st_mode & S_IWGRP) && !contains(trustedGids, s.st_gid)) {
		errors.push_back(path + " is not secure: it can be modified by group "
			+ lookupSystemGroupnameByGid(s.st_gid));
		return false;
	}

	if (s.st_mode & S_IWOTH) {
		errors.push_back(path + " is not secure: it can be modified by anybody");
		return false;
	}

	return true;
}

bool
isPathProbablySecureForRootUse(const StaticString &path, vector<string> &errors,
	vector<string> &checkErrors)
{
	string fullPath = absolutizePath(path);
	vector<gid_t> trustedGids = getTrustedSystemGroups();
	bool result = true;

	while (!fullPath.empty() && fullPath != "/") {
		result = isSinglePathProbablySecureForRootUse(fullPath, trustedGids,
			errors, checkErrors) && result;
		fullPath = extractDirName(fullPath);
	}

	return result;
}


static bool
isDirModifiableByOthers(const string &dir, const vector<uid_t> &trustedUids,
	const vector<gid_t> &trustedGids, bool isParent)
{
	struct stat s;
	int ret;

	do {
		ret = stat(dir.c_str(), &s);
	} while (ret == -1 && errno == EINTR);
	if (ret == -1) {
		// Doesn't exist or can't be checked. A missing directory can only be
		// created through its parent, which is checked separately.
		return false;
	}

	if (!contains(trustedUids, s.st_uid)) {
		return true;
	}
	bool writable =
		((s.st_mode & S_IWGRP) && !contains(trustedGids, s.st_gid))
		|| (s.st_mode & S_IWOTH);
	return writable && (isParent || !(s.st_mode & S_ISVTX));
}

// Checks `parent` and the directories above it.
static string
findDirModifiableByOthersFrom(string parent, const vector<uid_t> &trustedUids,
	const vector<gid_t> &trustedGids)
{
	bool isParent = true;
	while (true) {
		if (isDirModifiableByOthers(parent, trustedUids, trustedGids, isParent)) {
			return parent;
		}
		if (parent == "/" || parent.empty()) {
			return string();
		}
		parent = extractDirName(parent);
		isParent = false;
	}
}

string
findDirModifiableByOthers(const StaticString &path,
	const vector<uid_t> &trustedUids, const vector<gid_t> &trustedGids)
{
	string absPath = absolutizePath(path);
	string parent = extractDirName(absPath);
	string result = findDirModifiableByOthersFrom(parent, trustedUids, trustedGids);
	if (!result.empty()) {
		return result;
	}

	// If the file exists and is a symlink, then the directories of its
	// target matter too.
	string resolvedParent;
	try {
		resolvedParent = extractDirName(canonicalizePath(absPath));
	} catch (const FileSystemException &) {
		try {
			resolvedParent = canonicalizePath(parent);
		} catch (const FileSystemException &) {
			// The parent doesn't exist (yet), so only its ancestors matter.
			return string();
		}
	}
	if (resolvedParent == parent) {
		return string();
	}
	return findDirModifiableByOthersFrom(resolvedParent, trustedUids, trustedGids);
}

string
findDirModifiableByNonRoot(const StaticString &path) {
	return findDirModifiableByOthers(path, vector<uid_t>(1, 0), getTrustedSystemGroups());
}

void
checkPathSafeForRootWrite(const StaticString &path, const StaticString &description) {
	if (geteuid() != 0) {
		return;
	}
	string dir = findDirModifiableByNonRoot(path);
	if (!dir.empty()) {
		throw SecurityException("Refusing to write the " + description + " "
			+ path + " as root: " + dir + " can be modified by users other than"
			" root, who could then redirect this write to any file through a"
			" symlink. Please choose a location where every directory is owned"
			" by root and not writable by others (group-writable only by group"
			" root, wheel, adm or syslog), or fix the permissions of " + dir + ".");
	}
}


} // namespace Passenger
