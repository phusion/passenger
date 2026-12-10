#include <TestSupport.h>
#include <FileTools/FileManip.h>
#include <FileTools/PathManip.h>
#include <FileTools/PathSecurityCheck.h>
#include <unistd.h>
#include <sys/stat.h>
#include <algorithm>

using namespace Passenger;
using namespace std;

namespace tut {
	struct FileTools_PathSecurityCheckTest: public TestBase {
		string tmpPath;
		TempDir tmpDir;
		vector<string> errors, checkErrors;

		FileTools_PathSecurityCheckTest()
			: tmpPath("/tmp/pathsecuritychecktest." + toString(getpid())),
			  tmpDir(tmpPath)
			{ }
	};

	DEFINE_TEST_GROUP(FileTools_PathSecurityCheckTest);

	static gid_t getFileGid(const string &path) {
		struct stat s;
		if (stat(path.c_str(), &s) == -1) {
			int e = errno;
			throw FileSystemException("Cannot stat", e, path);
		}
		return s.st_gid;
	}

	#define ONLY_RUN_AS_ROOT() \
		do { \
			if (geteuid() != 0) { \
				return; \
			} \
		} while (false)

	TEST_METHOD(1) {
		set_test_name("It succeeds if no directory in the path is writable by a non-root user");
		ONLY_RUN_AS_ROOT();

		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b/c", "u=rwx,g=rx,o=rx");

		ensure("(1)", isPathProbablySecureForRootUse(tmpPath + "/a/b/c",
			errors, checkErrors));
		ensure_equals("(2)", errors.size(), 0u);
		ensure_equals("(3)", checkErrors.size(), 0u);
	}

	TEST_METHOD(2) {
		set_test_name("It fails if parts of the path is owned by a non-root user");
		ONLY_RUN_AS_ROOT();

		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b/c", "u=rwx,g=rx,o=rx");
		chown((tmpPath + "/a").c_str(), 1, 0);

		ensure("(1)", !isPathProbablySecureForRootUse(tmpPath + "/a/b/c",
			errors, checkErrors));
		ensure_equals("(2)", errors.size(), 1u);
		ensure_equals("(3)", checkErrors.size(), 0u);
		ensure("(4)", containsSubstring(errors[0],
			tmpPath + "/a is not secure: it can be modified by user"));
	}

	// Returns a gid that isn't one of getTrustedSystemGroups().
	static gid_t untrustedGid() {
		vector<gid_t> trusted = getTrustedSystemGroups();
		gid_t gid = 1;
		while (std::find(trusted.begin(), trusted.end(), gid) != trusted.end()) {
			gid++;
		}
		return gid;
	}

	TEST_METHOD(3) {
		set_test_name("It fails if parts of the path is writable by an untrusted group");
		ONLY_RUN_AS_ROOT();

		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rwx,o=rx");
		makeDirTree(tmpPath + "/a/b/c", "u=rwx,g=rx,o=rx");
		chown((tmpPath + "/a/b").c_str(), 0, untrustedGid());

		ensure("(1)", !isPathProbablySecureForRootUse(tmpPath + "/a/b/c",
			errors, checkErrors));
		ensure_equals("(2)", errors.size(), 1u);
		ensure_equals("(3)", checkErrors.size(), 0u);
		ensure("(4)", containsSubstring(errors[0],
			tmpPath + "/a/b is not secure: it can be modified by group"));
	}

	TEST_METHOD(4) {
		set_test_name("It fails if parts of the path is world-writable");
		ONLY_RUN_AS_ROOT();

		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rwx");
		makeDirTree(tmpPath + "/a/b/c", "u=rwx,g=rx,o=rx");

		ensure("(1)", !isPathProbablySecureForRootUse(tmpPath + "/a/b/c",
			errors, checkErrors));
		ensure_equals("(2)", errors.size(), 1u);
		ensure_equals("(3)", checkErrors.size(), 0u);
		ensure("(4)", containsSubstring(errors[0],
			tmpPath + "/a/b is not secure: it can be modified by anybody"));
	}

	TEST_METHOD(5) {
		set_test_name("It does not fail if parts of the path is group- or world-writable as long as it's sticky");
		ONLY_RUN_AS_ROOT();

		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rwx,o=rwx,+t");
		makeDirTree(tmpPath + "/a/b/c", "u=rwx,g=rx,o=rx");

		ensure("(1)", isPathProbablySecureForRootUse(tmpPath + "/a/b/c",
			errors, checkErrors));
		ensure_equals("(2)", errors.size(), 0u);
		ensure_equals("(3)", checkErrors.size(), 0u);
	}


	TEST_METHOD(6) {
		set_test_name("It does not fail if parts of the path is writable by the root group");
		ONLY_RUN_AS_ROOT();

		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rwx,o=rx");
		makeDirTree(tmpPath + "/a/b/c", "u=rwx,g=rx,o=rx");
		chown((tmpPath + "/a/b").c_str(), 0, 0);

		ensure("(1)", isPathProbablySecureForRootUse(tmpPath + "/a/b/c",
			errors, checkErrors));
		ensure_equals("(2)", errors.size(), 0u);
	}


	/***** findDirModifiableByOthers() *****/

	// These tests run as a normal user. They trust that user as well as root
	// (who owns the ancestors of tmpPath), unless a test says otherwise.

	static vector<uid_t> trustedUids() {
		vector<uid_t> result;
		result.push_back(0);
		result.push_back(getuid());
		return result;
	}

	static vector<gid_t> rootGroupOnly() {
		return vector<gid_t>(1, 0);
	}

	// When the tests run as root (as on CI), the directories they create belong
	// to root and group root, which are always trusted. Tests that need an
	// untrusted owner or group use this to give a directory to uid or gid 1
	// (daemon on Linux and macOS). A non-root run needs no change: there, the
	// test user and its group are untrusted unless a test trusts them.
	static void chownIfRoot(const string &path, uid_t uid, gid_t gid) {
		if (geteuid() == 0 && chown(path.c_str(), uid, gid) == -1) {
			int e = errno;
			throw FileSystemException("Cannot chown", e, path);
		}
	}

	TEST_METHOD(10) {
		set_test_name("findDirModifiableByOthers() returns nothing if only trusted users can modify the directories");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		ensure_equals(findDirModifiableByOthers(tmpPath + "/a/b/x.log",
			trustedUids(), rootGroupOnly()), "");
	}

	TEST_METHOD(11) {
		set_test_name("findDirModifiableByOthers() returns a directory that an untrusted user owns");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		chownIfRoot(tmpPath + "/a/b", 1, (gid_t) -1);
		ensure_equals(findDirModifiableByOthers(tmpPath + "/a/b/x.log",
			vector<uid_t>(1, 0), rootGroupOnly()), tmpPath + "/a/b");
	}

	TEST_METHOD(12) {
		set_test_name("findDirModifiableByOthers() returns an ancestor directory that is writable by an untrusted group");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rwx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		chownIfRoot(tmpPath + "/a", (uid_t) -1, 1);
		ensure_equals("(1)", findDirModifiableByOthers(tmpPath + "/a/b/x.log",
			trustedUids(), rootGroupOnly()), tmpPath + "/a");

		vector<gid_t> gids = rootGroupOnly();
		gids.push_back(getFileGid(tmpPath + "/a"));
		ensure_equals("(2) Trusted groups may write",
			findDirModifiableByOthers(tmpPath + "/a/b/x.log", trustedUids(), gids), "");
	}

	TEST_METHOD(13) {
		set_test_name("findDirModifiableByOthers() treats sticky world-writable directories as safe, except as the parent");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rwx,o=rwx,+t");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		ensure_equals("(1)", findDirModifiableByOthers(tmpPath + "/a/b/x.log",
			trustedUids(), rootGroupOnly()), "");
		// Others can't replace entries they don't own in the parent, but can
		// create the file name first, as a symlink.
		ensure_equals("(2)", findDirModifiableByOthers(tmpPath + "/a/x.log",
			trustedUids(), rootGroupOnly()), tmpPath + "/a");
	}

	TEST_METHOD(14) {
		set_test_name("findDirModifiableByOthers() returns a world-writable ancestor directory");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rwx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		ensure_equals(findDirModifiableByOthers(tmpPath + "/a/b/x.log",
			trustedUids(), rootGroupOnly()), tmpPath + "/a");
	}

	static void makeSymlink(const string &target, const string &path) {
		if (symlink(target.c_str(), path.c_str()) == -1) {
			int e = errno;
			throw FileSystemException("Cannot create symlink", e, path);
		}
	}

	TEST_METHOD(15) {
		set_test_name("findDirModifiableByOthers() checks the directories that a symlink in the path goes through");
		makeDirTree(tmpPath + "/safe", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/unsafe", "u=rwx,g=rx,o=rwx");
		makeDirTree(tmpPath + "/unsafe/target", "u=rwx,g=rx,o=rx");
		makeSymlink(tmpPath + "/unsafe/target", tmpPath + "/safe/link");
		// The result is the resolved path, so canonicalize tmpPath too: on
		// macOS, /tmp is a symlink to /private/tmp.
		ensure_equals(findDirModifiableByOthers(tmpPath + "/safe/link/x.log",
			trustedUids(), rootGroupOnly()), canonicalizePath(tmpPath) + "/unsafe");
	}

	TEST_METHOD(16) {
		set_test_name("findDirModifiableByOthers() checks the directories of the target if the file itself is a symlink");
		makeDirTree(tmpPath + "/safe", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/unsafe", "u=rwx,g=rx,o=rwx");
		createFile(tmpPath + "/unsafe/x.log", "");
		makeSymlink(tmpPath + "/unsafe/x.log", tmpPath + "/safe/x.log");
		ensure_equals(findDirModifiableByOthers(tmpPath + "/safe/x.log",
			trustedUids(), rootGroupOnly()), canonicalizePath(tmpPath) + "/unsafe");
	}

	// Fake group lookups for getTrustedSystemGroups(). "adm" exists with gid
	// 4, the other groups fail with the error in `fakeGroupLookupError`.
	static int fakeGroupLookupError;

	static bool fakeLookupGroup(const StaticString &name, OsGroup &result) {
		if (name == "adm") {
			result.grp.gr_gid = 4;
			return true;
		}
		throw SystemException("Error looking up OS group account " + name,
			fakeGroupLookupError);
	}

	TEST_METHOD(17) {
		set_test_name("getTrustedSystemGroups() skips groups whose lookup fails "
			"with an error that may mean the group doesn't exist");
		fakeGroupLookupError = ENOENT;
		vector<gid_t> gids = getTrustedSystemGroups(fakeLookupGroup);
		ensure_equals("(1)", gids.size(), 2u);
		ensure_equals("(2)", gids[0], (gid_t) 0);
		ensure_equals("(3)", gids[1], (gid_t) 4);
	}

	TEST_METHOD(18) {
		set_test_name("getTrustedSystemGroups() propagates other lookup errors");
		fakeGroupLookupError = EIO;
		try {
			getTrustedSystemGroups(fakeLookupGroup);
			fail("SystemException expected");
		} catch (const SystemException &e) {
			ensure_equals(e.code(), EIO);
		}
	}
}
