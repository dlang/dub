/+ dub.sdl:
	name "issue1402-describe-error"
+/
module issue1402_describe_error;

import std.algorithm : canFind;
import std.conv : to;
import std.exception : enforce;
import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
import std.json : parseJSON;
import std.path : absolutePath, buildPath, dirName;
import std.process : environment, pipeProcess, Redirect, wait;
import std.random : uniform;

void main()
{
	version (Windows) enum exe = ".exe";
	else enum exe = "";

	const dub = environment.get("DUB", buildPath(__FILE_FULL_PATH__.dirName.dirName, "bin", "dub" ~ exe));
	const compiler = environment.get("DC", "dmd");
	const work = buildPath(tempDir.absolutePath, "dub-issue1402-" ~ uniform(ulong.min, ulong.max).to!string);
	mkdirRecurse(buildPath(work, "source"));
	scope (exit) rmdirRecurse(work);
	write(buildPath(work, "source", "app.d"), "void main() {}");

	// Returns the messages on stderr, stdout has to stay valid JSON
	string describe(string recipe, size_t targets)
	{
		write(buildPath(work, "dub.json"), recipe);
		auto p = pipeProcess([dub, "describe", "--root=" ~ work, "--skip-registry=all", "--compiler=" ~ compiler],
			Redirect.stdout | Redirect.stderr, ["DUB_HOME": buildPath(work, "dub-home")]);
		string output, messages;
		foreach (line; p.stdout.byLine) output ~= line ~ "\n";
		foreach (line; p.stderr.byLine) messages ~= line ~ "\n";
		enforce(wait(p.pid) == 0, messages);
		enforce(output.parseJSON["targets"].array.length == targets, output);
		return messages;
	}

	auto messages = describe(`{"name": "foo", "lflags": ["$DUB_ISSUE1402_UNDEFINED"]}`, 0);
	enforce(messages.canFind("Invalid variable: DUB_ISSUE1402_UNDEFINED"), "Error is not shown:\n" ~ messages);

	// No false alarms for valid packages and for packages without a target to build
	messages = describe(`{"name": "foo"}`, 1);
	enforce(!messages.canFind("Skipping targets"), messages);
	messages = describe(`{"name": "foo", "targetType": "none"}`, 0);
	enforce(!messages.canFind("Skipping targets"), messages);
	messages = describe(`{"name": "foo", "targetType": "sourceLibrary"}`, 0);
	enforce(!messages.canFind("Skipping targets"), messages);
}
