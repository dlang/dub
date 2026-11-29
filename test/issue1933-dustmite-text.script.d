/+ dub.sdl:
	name "dustmite-literal-output-test"
+/
module dustmite_literal_output_test;

import std.exception : enforce;
import std.path : buildPath, dirName;
import std.process : Config, environment, execute;

void main()
{
	auto fixture = buildPath(__FILE_FULL_PATH__.dirName, "dustmite-no-redirect-test");
	auto cmd = [environment["DUB"], "dustmite", "--test-package=dustmite-no-redirect-test",
		"--compiler=" ~ environment.get("DC", "dmd")];

	void check(int status, string[] options...)
	{
		auto result = execute(cmd ~ options, null, Config.none, size_t.max, fixture);
		enforce(result.status == status, result.output);
	}

	check(0, "--program-text=This text should be shown!");
	check(3, "--program-text=This.text");
	check(0, "--program-regex=This.text");
	check(3, "--program-regex=This.text", "--program-text=missing");
	check(3, "--compiler-text=missing");
	check(3, "--linker-text=missing");
	check(3, "--build-mode=allAtOnce", "--linker-text=missing");
}
