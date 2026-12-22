/+ dub.sdl:
	name "issue2832-path-only-rebuild"
+/
module issue2832_path_only_rebuild;

import core.thread : Thread;
import core.time : seconds;
import std.algorithm : canFind;
import std.conv : to;
import std.exception : enforce;
import std.file : mkdirRecurse, remove, rmdirRecurse, tempDir, write;
import std.path : absolutePath, buildPath, dirName;
import std.process : Config, environment, execute;
import std.random : uniform;
import std.string : strip;

void main()
{
	version (Windows) enum exe = ".exe";
	else enum exe = "";

	const dub = environment.get("DUB", buildPath(__FILE_FULL_PATH__.dirName.dirName, "bin", "dub" ~ exe));
	const compiler = environment.get("DC", "dmd");
	const work = buildPath(tempDir.absolutePath, "dub-issue2832-" ~ uniform(ulong.min, ulong.max).to!string);
	const project = buildPath(work, "project");
	const selections = buildPath(project, "dub.selections.json");
	mkdirRecurse(buildPath(project, "source"));
	scope (exit) rmdirRecurse(work);

	string buildOutput(string directory, string packageName = null)
	{
		auto args = [dub, "build", "--build-timings", "--skip-registry=all", "--compiler=" ~ compiler];
		if (packageName)
			args ~= packageName;
		const result = execute(args, ["DUB_HOME": buildPath(work, "dub-home")],
			Config.none, size_t.max, directory);
		enforce(result.status == 0, result.output);
		return result.output;
	}

	write(buildPath(project, "dub.json"), `{
		"name": "relink-fixture",
		"targetType": "executable",
		"dependencies": { "relink-helper": { "path": "../local" } }
	}`);
	write(buildPath(project, "source", "app.d"), `
		import std.stdio : writeln;
		extern(C) int answer();
		void main() { writeln(answer()); }
	`);

	mkdirRecurse(buildPath(work, "shared-imports"));
	foreach (dir, value; ["local": "42", "replacement": "99"])
	{
		const library = buildPath(work, dir);
		mkdirRecurse(buildPath(library, "source"));
		write(buildPath(library, "dub.json"), `{
			"name": "relink-helper",
			"targetType": "staticLibrary",
			"importPaths": ["../shared-imports"]
		}`);
		write(buildPath(library, "source", "answer.d"), "extern(C) int answer() { return " ~ value ~ "; }");
		buildOutput(library);
	}

	// Build the archives before testing the executable's cache, so library
	// creation does not race the filesystem timestamp of the linked target.
	Thread.sleep(1.seconds);

	void build(bool cached, string answer, string packageName = null)
	{
		const output = buildOutput(project, packageName);
		enforce(output.canFind("No compiler or linker invocations") == cached,
			cached ? "Unchanged project rebuilt:\n" ~ output : "Expected a rebuild:\n" ~ output);

		const ran = execute([buildPath(project, "relink-fixture" ~ exe)]);
		enforce(ran.status == 0 && ran.output.strip == answer, "Wrong library linked: " ~ ran.output);
	}

	build(false, "42");
	build(true, "42");

	// Ensure the filesystem records a selections-file change after the build.
	Thread.sleep(1.seconds);
	enum replacement = `{"fileVersion":1,"versions":{"relink-helper":{"path":"../replacement"}}}`;
	write(selections, replacement);
	build(false, "99");
	build(true, "99");

	Thread.sleep(1.seconds);
	write(selections, replacement ~ "\n");
	build(false, "99");
	build(true, "99");

	remove(selections);
	buildPath(project, "relink-fixture" ~ exe).remove();
	// Removing the output copy forces DUB to restore the correct cached binary.
	build(true, "42");

	// SDC uses version constraints to refer to other subpackages in its own recipe.
	mkdirRecurse(buildPath(project, "support"));
	write(buildPath(project, "support", "support.d"), "module support;");
	write(buildPath(project, "dub.json"), `{
		"name": "relink-fixture",
		"targetType": "none",
		"subPackages": [
			{
				"name": "app",
				"targetType": "executable",
				"targetName": "relink-fixture",
				"sourcePaths": ["source"],
				"dependencies": {
					"relink-helper": { "path": "../local" },
					"relink-fixture:support": "*"
				}
			},
			{ "name": "support", "targetType": "sourceLibrary", "sourcePaths": ["support"] }
		]
	}`);
	build(false, "42", "relink-fixture:app");
	build(true, "42", "relink-fixture:app");
}
