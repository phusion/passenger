#include <TestSupport.h>
#include <AppLocalConfigFileUtils.h>
#include <FileTools/FileManip.h>

using namespace Passenger;
using namespace std;

namespace tut {
	struct AppLocalConfigFileUtilsTest: public TestBase {
		TempDir tmpDir;

		AppLocalConfigFileUtilsTest()
			: tmpDir("tmp.applocalconfig")
			{ }

		void writeConfig(const string &content) {
			createFile("tmp.applocalconfig/Passengerfile.json", content);
		}

		void ensureRejected(const string &content) {
			writeConfig(content);
			try {
				parseAppLocalConfigFile("tmp.applocalconfig");
				fail("RuntimeException expected");
			} catch (const RuntimeException &e) {
				ensure(string(e.what()).find("must not contain") != string::npos);
			}
		}
	};

	DEFINE_TEST_GROUP(AppLocalConfigFileUtilsTest);

	TEST_METHOD(1) {
		set_test_name("It parses app_start_command");
		writeConfig("{ \"app_start_command\": \"node app.js --port=$PORT\" }");
		AppLocalConfig config = parseAppLocalConfigFile("tmp.applocalconfig");
		ensure_equals(config.appStartCommand, "node app.js --port=$PORT");
	}

	TEST_METHOD(2) {
		set_test_name("It rejects an app_start_command containing CR or LF");
		// The web server modules forward app_start_command as a header line
		// to the Core, so these would inject extra (trusted) header lines.
		ensureRejected("{ \"app_start_command\": \"node app.js\\u000d\\u000a"
			"!~PASSENGER_APP_LOG_FILE: /tmp/foo\" }");
		ensureRejected("{ \"app_start_command\": \"node app.js\\r\" }");
		ensureRejected("{ \"app_start_command\": \"node app.js\\n\" }");
	}

	TEST_METHOD(3) {
		set_test_name("It rejects an app_start_command containing NUL");
		ensureRejected("{ \"app_start_command\": \"node app.js\\u0000foo\" }");
	}
}
