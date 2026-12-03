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


static bool
isSinglePathProbablySecureForRootUse(const string &path,
	vector<string> &errors, vector<string> &checkErrors)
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

	if (s.st_mode & S_IWGRP) {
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
	bool result = true;

	while (!fullPath.empty() && fullPath != "/") {
		result = isSinglePathProbablySecureForRootUse(fullPath, errors, checkErrors)
			&& result;
		fullPath = extractDirName(fullPath);
	}

	return result;
}


static bool
isDirModifiableByUser(const string &dir, uid_t uid, const vector<gid_t> &gids,
	bool isParent)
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

	if (s.st_uid == uid) {
		return true;
	}
	bool writable =
		((s.st_mode & S_IWGRP) && std::find(gids.begin(), gids.end(), s.st_gid) != gids.end())
		|| (s.st_mode & S_IWOTH);
	return writable && (isParent || !(s.st_mode & S_ISVTX));
}

// Checks `parent` and the directories above it.
static string
findDirModifiableByUserFrom(string parent, uid_t uid, const vector<gid_t> &gids) {
	bool isParent = true;
	while (true) {
		if (isDirModifiableByUser(parent, uid, gids, isParent)) {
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
findDirModifiableByUser(const StaticString &path, uid_t uid, const vector<gid_t> &gids) {
	string parent = extractDirName(absolutizePath(path));
	string result = findDirModifiableByUserFrom(parent, uid, gids);
	if (!result.empty()) {
		return result;
	}

	string resolvedParent;
	try {
		resolvedParent = canonicalizePath(parent);
	} catch (const FileSystemException &) {
		// The parent doesn't exist (yet), so only its ancestors matter.
		return string();
	}
	if (resolvedParent == parent) {
		return string();
	}
	return findDirModifiableByUserFrom(resolvedParent, uid, gids);
}

string
findDirModifiableByUser(const StaticString &path, const StaticString &username) {
	OsUser user;
	if (!lookupSystemUserByName(username, user)) {
		throw RuntimeException("User '" + username + "' does not exist");
	}

	#ifdef __APPLE__
		int groups[1024];
	#else
		gid_t groups[1024];
	#endif
	int ngroups = sizeof(groups) / sizeof(groups[0]);
	if (getgrouplist(user.pwd.pw_name, user.pwd.pw_gid, groups, &ngroups) == -1) {
		throw RuntimeException("Cannot look up the groups of user '" + username
			+ "': the user is in too many groups");
	}
	vector<gid_t> gids;
	for (int i = 0; i < ngroups; i++) {
		gids.push_back((gid_t) groups[i]);
	}

	return findDirModifiableByUser(path, user.pwd.pw_uid, gids);
}


} // namespace Passenger
