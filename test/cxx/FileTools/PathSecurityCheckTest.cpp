#include <TestSupport.h>
#include <FileTools/FileManip.h>
#include <FileTools/PathManip.h>
#include <FileTools/PathSecurityCheck.h>
#include <unistd.h>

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

	TEST_METHOD(3) {
		set_test_name("It fails if parts of the path is group-writable");
		ONLY_RUN_AS_ROOT();

		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rwx,o=rx");
		makeDirTree(tmpPath + "/a/b/c", "u=rwx,g=rx,o=rx");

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


	/***** findDirModifiableByUser() *****/

	// These tests run as a normal user. They pass a made-up uid that owns
	// nothing, or the test user's own uid, as the user to check.

	static uid_t otherUid() {
		return getuid() + 12345;
	}

	TEST_METHOD(10) {
		set_test_name("findDirModifiableByUser() returns nothing if the user can't modify any directory in the path");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		ensure_equals(findDirModifiableByUser(tmpPath + "/a/b/x.log",
			otherUid(), vector<gid_t>()), "");
	}

	TEST_METHOD(11) {
		set_test_name("findDirModifiableByUser() returns the parent directory if the user owns it");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		ensure_equals(findDirModifiableByUser(tmpPath + "/a/b/x.log",
			getuid(), vector<gid_t>()), tmpPath + "/a/b");
	}

	TEST_METHOD(12) {
		set_test_name("findDirModifiableByUser() returns an ancestor directory that is writable by a group of the user");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rwx,o=rx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		vector<gid_t> gids;
		gids.push_back(getgid());
		ensure_equals("(1)", findDirModifiableByUser(tmpPath + "/a/b/x.log",
			otherUid(), gids), tmpPath + "/a");
		ensure_equals("(2) Groups that the user isn't in don't matter",
			findDirModifiableByUser(tmpPath + "/a/b/x.log",
				otherUid(), vector<gid_t>()), "");
	}

	TEST_METHOD(13) {
		set_test_name("findDirModifiableByUser() treats sticky world-writable directories as safe, except as the parent");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rwx,o=rwx,+t");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		ensure_equals("(1)", findDirModifiableByUser(tmpPath + "/a/b/x.log",
			otherUid(), vector<gid_t>()), "");
		// The user can't replace other users' entries in the parent, but
		// can create the file name first, as a symlink.
		ensure_equals("(2)", findDirModifiableByUser(tmpPath + "/a/x.log",
			otherUid(), vector<gid_t>()), tmpPath + "/a");
	}

	TEST_METHOD(14) {
		set_test_name("findDirModifiableByUser() returns a world-writable ancestor directory");
		makeDirTree(tmpPath + "/a", "u=rwx,g=rx,o=rwx");
		makeDirTree(tmpPath + "/a/b", "u=rwx,g=rx,o=rx");
		ensure_equals(findDirModifiableByUser(tmpPath + "/a/b/x.log",
			otherUid(), vector<gid_t>()), tmpPath + "/a");
	}

	TEST_METHOD(15) {
		set_test_name("findDirModifiableByUser() checks the directories that a symlink in the path goes through");
		makeDirTree(tmpPath + "/safe", "u=rwx,g=rx,o=rx");
		makeDirTree(tmpPath + "/unsafe", "u=rwx,g=rx,o=rwx");
		makeDirTree(tmpPath + "/unsafe/target", "u=rwx,g=rx,o=rx");
		if (symlink((tmpPath + "/unsafe/target").c_str(), (tmpPath + "/safe/link").c_str()) == -1) {
			int e = errno;
			throw FileSystemException("Cannot create symlink", e, tmpPath + "/safe/link");
		}
		// The result is the resolved path, so canonicalize tmpPath too: on
		// macOS, /tmp is a symlink to /private/tmp.
		ensure_equals(findDirModifiableByUser(tmpPath + "/safe/link/x.log",
			otherUid(), vector<gid_t>()), canonicalizePath(tmpPath) + "/unsafe");
	}
}
