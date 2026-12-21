#include <TestSupport.h>
#include <Watchdog/AgentWatcher.h>

#include <sys/types.h>
#include <sys/wait.h>
#include <signal.h>
#include <unistd.h>
#ifdef __linux__
	#include <sys/prctl.h>
#endif

using namespace Passenger;
using namespace Passenger::Watchdog;
using namespace std;

namespace tut {
	// Exposes the protected static helpers under test. Never instantiated.
	struct TestableAgentWatcher: public AgentWatcher {
		using AgentWatcher::killOrphanedProcessGroup;
		using AgentWatcher::timedWaitPid;
	};

	struct Watchdog_AgentWatcherTest: public TestBase {
		vector<pid_t> orphans;

		~Watchdog_AgentWatcherTest() {
			for (unsigned int i = 0; i < orphans.size(); i++) {
				kill(orphans[i], SIGKILL);
				waitpid(orphans[i], NULL, 0);
			}
			#ifdef __linux__
				prctl(PR_SET_CHILD_SUBREAPER, 0);
			#endif
		}

		#ifdef __linux__
		/**
		 * Simulates a crashed agent: a process group leader that exits while
		 * its child (a stand-in for an app process) is still running.
		 *
		 * Returns the child's PID, and stores the PID of the (already reaped)
		 * leader, which is also the process group ID, in `leader`.
		 */
		pid_t createOrphan(bool ignoresSigterm, pid_t &leader) {
			// Orphans get reparented to us instead of to init, so that we can
			// observe which signal killed them.
			ensure_equals(prctl(PR_SET_CHILD_SUBREAPER, 1), 0);

			// The orphan reports its PID here once it is ready.
			int readyPipe[2];
			ensure_equals(pipe(readyPipe), 0);

			leader = fork();
			if (leader == 0) {
				setpgid(0, 0);
				if (fork() == 0) {
					if (ignoresSigterm) {
						signal(SIGTERM, SIG_IGN);
					}
					pid_t self = getpid();
					if (write(readyPipe[1], &self, sizeof(self)) != sizeof(self)) {
						_exit(1);
					}
					while (true) {
						pause();
					}
				}
				_exit(1);
			}
			close(readyPipe[1]);

			pid_t orphan;
			ssize_t ret = read(readyPipe[0], &orphan, sizeof(orphan));
			close(readyPipe[0]);
			ensure_equals(ret, (ssize_t) sizeof(orphan));
			orphans.push_back(orphan);

			ensure_equals(waitpid(leader, NULL, 0), leader);
			ensure_equals(getpgid(orphan), leader);
			return orphan;
		}

		static void reap(pid_t pid, int *status, pid_t *result) {
			*result = syscalls::waitpid(pid, status, 0);
		}
		#endif
	};

	DEFINE_TEST_GROUP(Watchdog_AgentWatcherTest);

	#ifdef __linux__
	TEST_METHOD(1) {
		set_test_name("killOrphanedProcessGroup() terminates processes that a crashed "
			"agent left behind in its process group using SIGTERM, and returns "
			"once they are gone");

		pid_t leader;
		pid_t orphan = createOrphan(false, leader);

		// killOrphanedProcessGroup() only sees the group as empty once the
		// orphan has been reaped, so reap it in the background. This way the
		// grace period can be long without slowing down the test. It must be
		// long because the orphan can take hundreds of milliseconds to die:
		// Valgrind performs its leak check in the orphan upon SIGTERM.
		int status = 0;
		pid_t reapResult = -1;
		TempThread reaper(boost::bind(&reap, orphan, &status, &reapResult));
		TestableAgentWatcher::killOrphanedProcessGroup(leader, "test agent", 30000);
		reaper.join();
		orphans.clear();

		ensure_equals("orphan exited", reapResult, orphan);
		ensure("orphan was signaled", WIFSIGNALED(status));
		ensure_equals("orphan got SIGTERM", WTERMSIG(status), SIGTERM);
	}

	TEST_METHOD(2) {
		set_test_name("killOrphanedProcessGroup() uses SIGKILL for processes that "
			"are still there after the grace period");

		pid_t leader;
		pid_t orphan = createOrphan(true, leader);

		TestableAgentWatcher::killOrphanedProcessGroup(leader, "test agent", 100);

		int status;
		ensure_equals("orphan exited",
			TestableAgentWatcher::timedWaitPid(orphan, &status, 5000), orphan);
		orphans.clear();
		ensure("orphan was signaled", WIFSIGNALED(status));
		ensure_equals("orphan got SIGKILL", WTERMSIG(status), SIGKILL);
	}
	#endif
}
