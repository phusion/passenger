#include <TestSupport.h>
#include <SystemTools/UserDatabase.h>

#include <algorithm>

using namespace Passenger;
using namespace std;

namespace tut {
	#if defined(__linux__) || defined(__APPLE__) || defined(__FreeBSD__)
		// Fake getgrouplist() implementations for a user who is a member of
		// `fakeGroupCount` groups (including the primary group). They report a
		// too-small buffer the way the real platforms do.
		static int fakeGroupCount;

		static int
		fillFakeGroups(GetgrouplistGid group, GetgrouplistGid *groups, int capacity) {
			int filled = std::min(capacity, fakeGroupCount);
			for (int i = 0; i < filled; i++) {
				groups[i] = (i == 0) ? group : (GetgrouplistGid) (10000 + i);
			}
			return filled;
		}

		// glibc and FreeBSD: on failure, ngroups is set to the required size.
		static int
		fakeGetgrouplistReportingRequiredSize(const char *user, GetgrouplistGid group,
			GetgrouplistGid *groups, int *ngroups)
		{
			fillFakeGroups(group, groups, *ngroups);
			bool fits = *ngroups >= fakeGroupCount;
			*ngroups = fakeGroupCount;
			return fits ? fakeGroupCount : -1;
		}

		// macOS: on failure, ngroups is set to the number of entries filled in.
		static int
		fakeGetgrouplistReportingFilledSize(const char *user, GetgrouplistGid group,
			GetgrouplistGid *groups, int *ngroups)
		{
			bool fits = *ngroups >= fakeGroupCount;
			*ngroups = fillFakeGroups(group, groups, *ngroups);
			return fits ? *ngroups : -1;
		}

		static int
		fakeGetgrouplistAlwaysFailing(const char *user, GetgrouplistGid group,
			GetgrouplistGid *groups, int *ngroups)
		{
			return -1;
		}

		static void
		ensureFakeGroups(const vector<gid_t> &groups, gid_t primaryGid) {
			ensure_equals("Number of groups", groups.size(), (size_t) fakeGroupCount);
			ensure_equals("First group is the primary group", groups[0], primaryGid);
			ensure_equals("Last group", groups.back(), (gid_t) (10000 + fakeGroupCount - 1));
		}
	#endif

	struct SystemTools_UserDatabaseTest: public TestBase {
	};

	DEFINE_TEST_GROUP(SystemTools_UserDatabaseTest);

	#if defined(__linux__) || defined(__APPLE__) || defined(__FreeBSD__)
		/***** lookupSystemUserGroupList() *****/

		TEST_METHOD(1) {
			set_test_name("lookupSystemUserGroupList() returns the user's groups plus the primary group");
			const gid_t primaryGid = 54321;
			vector<gid_t> groups;

			ensure(lookupSystemUserGroupList("root", primaryGid, groups));
			ensure("Contains the primary group",
				std::find(groups.begin(), groups.end(), primaryGid) != groups.end());
		}

		TEST_METHOD(2) {
			// Regression test for GH-2618: spawning failed for users in more than 1024 groups.
			set_test_name("lookupSystemUserGroupList() supports more than 1024 groups"
				" (getgrouplist() reports the required size)");
			fakeGroupCount = 2000;
			vector<gid_t> groups;

			ensure(lookupSystemUserGroupList("someone", 123, groups,
				fakeGetgrouplistReportingRequiredSize));
			ensureFakeGroups(groups, 123);
		}

		TEST_METHOD(3) {
			set_test_name("lookupSystemUserGroupList() supports more than 1024 groups"
				" (getgrouplist() reports the filled size)");
			fakeGroupCount = 5000;
			vector<gid_t> groups;

			ensure(lookupSystemUserGroupList("someone", 123, groups,
				fakeGetgrouplistReportingFilledSize));
			ensureFakeGroups(groups, 123);
		}

		TEST_METHOD(4) {
			set_test_name("lookupSystemUserGroupList() gives up if getgrouplist() never succeeds");
			vector<gid_t> groups;

			ensure_not(lookupSystemUserGroupList("someone", 123, groups,
				fakeGetgrouplistAlwaysFailing));
		}
	#endif
}
