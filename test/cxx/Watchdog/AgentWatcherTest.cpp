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
	};

	DEFINE_TEST_GROUP(Watchdog_AgentWatcherTest);

	#ifdef __linux__
	TEST_METHOD(1) {
		set_test_name("killOrphanedProcessGroup() terminates processes that a crashed "
			"agent left behind in its process group, using SIGKILL for those "
			"that ignore SIGTERM");

		// Orphans get reparented to us instead of to init, so that we can
		// observe which signal killed them.
		ensure_equals(prctl(PR_SET_CHILD_SUBREAPER, 1), 0);

		// Each orphan reports {pid, ignoresSigterm} here once it is ready.
		int readyPipe[2];
		ensure_equals(pipe(readyPipe), 0);

		// Simulates an agent: a process group leader with two children
		// (stand-ins for app processes), which then crashes.
		pid_t leader = fork();
		if (leader == 0) {
			setpgid(0, 0);
			for (int ignoresSigterm = 0; ignoresSigterm <= 1; ignoresSigterm++) {
				if (fork() == 0) {
					if (ignoresSigterm) {
						signal(SIGTERM, SIG_IGN);
					}
					int report[2] = { (int) getpid(), ignoresSigterm };
					if (write(readyPipe[1], report, sizeof(report)) != sizeof(report)) {
						_exit(1);
					}
					while (true) {
						pause();
					}
				}
			}
			_exit(1);
		}
		close(readyPipe[1]);

		pid_t honorsSigterm = -1, ignoresSigterm = -1;
		for (int i = 0; i < 2; i++) {
			int report[2];
			ensure_equals(read(readyPipe[0], report, sizeof(report)), (ssize_t) sizeof(report));
			orphans.push_back(report[0]);
			if (report[1]) {
				ignoresSigterm = report[0];
			} else {
				honorsSigterm = report[0];
			}
		}
		close(readyPipe[0]);
		ensure_equals(waitpid(leader, NULL, 0), leader);
		ensure_equals(getpgid(honorsSigterm), leader);
		ensure_equals(getpgid(ignoresSigterm), leader);

		TestableAgentWatcher::killOrphanedProcessGroup(leader, "test agent", 100);

		int status;
		ensure_equals("process that honors SIGTERM exited",
			TestableAgentWatcher::timedWaitPid(honorsSigterm, &status, 5000), honorsSigterm);
		ensure("process that honors SIGTERM was signaled", WIFSIGNALED(status));
		ensure_equals("process that honors SIGTERM got SIGTERM", WTERMSIG(status), SIGTERM);

		ensure_equals("process that ignores SIGTERM exited",
			TestableAgentWatcher::timedWaitPid(ignoresSigterm, &status, 5000), ignoresSigterm);
		ensure("process that ignores SIGTERM was signaled", WIFSIGNALED(status));
		ensure_equals("process that ignores SIGTERM got SIGKILL", WTERMSIG(status), SIGKILL);

		orphans.clear();
	}
	#endif
}
