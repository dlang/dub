/**
	...

	Copyright: © 2012 Matthias Dondorff
	License: Subject to the terms of the MIT license, as written in the included LICENSE.txt file.
	Authors: Matthias Dondorff
*/
module dub.internal.utils;

import dub.internal.vibecompat.core.file;
import dub.internal.vibecompat.data.json;
import dub.internal.vibecompat.inet.url;
import dub.compilers.buildsettings : BuildSettings;
import dub.version_;
import dub.internal.logging;

import core.time : Duration;
import std.algorithm : canFind, startsWith;
import std.array : appender, array, replace;
import std.conv : to;
import std.exception : enforce;
import std.file;
import std.format;
import std.range;
import std.string : format;
import std.process;
import std.traits : isIntegral;
version(DubUseCurl)
{
	import std.net.curl;
	public import std.net.curl : HTTPStatusException;
}

public import dub.internal.temp_files;

/**
 * Obtain a lock for a file at the given path.
 *
 * If the file cannot be locked within the given duration,
 * an exception is thrown. The file will be created if it does not yet exist.
 * Deleting the file is not safe as another process could create a new file
 * with the same name.
 * The returned lock will get unlocked upon destruction.
 *
 * Params:
 *   path = path to file that gets locked
 *   timeout = duration after which locking failed
 *
 * Returns:
 *   The locked file or an Exception on timeout.
 */
auto lockFile(string path, Duration timeout)
{
	import core.thread : Thread;
	import std.datetime, std.stdio : File;
	import std.algorithm : move;

	// Just a wrapper to hide (and destruct) the locked File.
	static struct LockFile
	{
		// The Lock can't be unlinked as someone could try to lock an already
		// opened fd while a new file with the same name gets created.
		// Exclusive file system locks (O_EXCL, mkdir) could be deleted but
		// aren't automatically freed when a process terminates, see #1149.
		private File f;
	}

	auto file = File(path, "w");
	auto t0 = Clock.currTime();
	auto dur = 1.msecs;
	while (true)
	{
		if (file.tryLock())
			return LockFile(move(file));
		enforce(Clock.currTime() - t0 < timeout, "Failed to lock '"~path~"'.");
		if (dur < 1024.msecs) // exponentially increase sleep time
			dur *= 2;
		Thread.sleep(dur);
	}
}

bool isWritableDir(NativePath p, bool create_if_missing = false)
{
	import std.random;
	auto fname = p ~ format("__dub_write_test_%08X", uniform(0, uint.max));
	if (create_if_missing)
		ensureDirectory(p);
	try writeFile(fname, "Canary");
	catch (Exception) return false;
	remove(fname.toNativeString());
	return true;
}

Json jsonFromFile(NativePath file, bool silent_fail = false) {
	if( silent_fail && !existsFile(file) ) return Json.emptyObject;
	auto text = readText(file);
	return parseJsonString(text, file.toNativeString());
}

/**
	Read package info file content from archive.
	File needs to be in root folder or in first
	sub folder.

	Params:
		zip = path to archive file
		fileName = Package file name
	Returns:
		package file content.
*/
string packageInfoFileFromZip(NativePath zip, out string fileName) {
	import std.zip : ZipArchive, ArchiveMember;
	import dub.package_ : packageInfoFiles;

	auto b = readFile(zip);
	auto archive = new ZipArchive(b);
	alias PSegment = typeof (NativePath.init.head);
	foreach (ArchiveMember am; archive.directory) {
		auto path = NativePath(am.name).bySegment.array;
		foreach (fil; packageInfoFiles) {
			if ((path.length == 1 && path[0] == fil.filename) || (path.length == 2 && path[$-1].name == fil.filename)) {
				fileName = fil.filename;
				return stripUTF8Bom(cast(string) archive.expand(archive.directory[am.name]));
			}
		}
	}
	throw new Exception("No package descriptor found");
}

void writeJsonFile(NativePath path, Json json)
{
	auto app = appender!string();
	app.writePrettyJsonString(json);
	writeFile(path, app.data);
}

/// Performs a write->delete->rename sequence to atomically "overwrite" the destination file
void atomicWriteJsonFile(NativePath path, Json json)
{
	import std.random : uniform;
	auto tmppath = path.parentPath ~ format("%s.%s.tmp", path.head.name, uniform(0, int.max));
	auto app = appender!string();
	app.writePrettyJsonString(json);
	writeFile(tmppath, app.data);
	if (existsFile(path)) removeFile(path);
	moveFile(tmppath, path);
}

void runCommand(string command, string[string] env, string workDir)
{
	runCommands((&command)[0 .. 1], env, workDir);
}

void runCommands(in string[] commands, string[string] env, string workDir)
{
	import std.stdio : stdin, stdout, stderr, File;

	version(Windows) enum nullFile = "NUL";
	else version(Posix) enum nullFile = "/dev/null";
	else static assert(0);

	auto childStdout = stdout;
	auto childStderr = stderr;
	auto config = Config.retainStdout | Config.retainStderr;

	// Disable child's stdout/stderr depending on LogLevel
	auto logLevel = getLogLevel();
	if(logLevel >= LogLevel.warn)
		childStdout = File(nullFile, "w");
	if(logLevel >= LogLevel.none)
		childStderr = File(nullFile, "w");

	foreach(cmd; commands){
		logDiagnostic("Running %s", cmd);
		Pid pid;
		pid = spawnShell(cmd, stdin, childStdout, childStderr, env, config, workDir);
		auto exitcode = pid.wait();
		enforce(exitcode == 0, "Command failed with exit code "
			~ to!string(exitcode) ~ ": " ~ cmd);
	}
}

version (Have_vibe_d_http)
	public import vibe.http.common : HTTPStatusException;

/**
	Downloads a file from the specified URL.

	Any redirects will be followed until the actual file resource is reached or if the redirection
	limit of 10 is reached. Note that only HTTP(S) is currently supported.

	The download times out if a connection cannot be established within
	`timeout` ms, or if the average transfer rate drops below 10 bytes / s for
	more than `timeout` seconds.  Pass `0` as `timeout` to disable both timeout
	mechanisms.

	Note: Timeouts are only implemented when curl is used (DubUseCurl).
*/
private void download(string url, string filename, uint timeout = 8)
{
	version(DubUseCurl) {
		auto conn = HTTP();
		setupHTTPClient(conn, timeout);
		logDebug("Storing %s...", url);
		std.net.curl.download(url, filename, conn);
		// workaround https://issues.dlang.org/show_bug.cgi?id=18318
		auto sl = conn.statusLine;
		logDebug("Download %s %s", url, sl);
		if (sl.code / 100 != 2)
			throw new HTTPStatusException(sl.code,
				"Downloading %s failed with %d (%s).".format(url, sl.code, sl.reason));
	} else version (Have_vibe_d_http) {
		import vibe.http.client : HTTPClient;
		import vibe.inet.urltransfer;
		HTTPClient.setUserAgentString(dubUserAgent());
		vibe.inet.urltransfer.download(url, filename);
	} else assert(false);
}
/// ditto
private void download(URL url, NativePath filename, uint timeout = 8)
{
	download(url.toString(), filename.toNativeString(), timeout);
}
/// ditto
private ubyte[] download(string url, uint timeout = 8)
{
	version(DubUseCurl) {
		auto conn = HTTP();
		setupHTTPClient(conn, timeout);
		logDebug("Getting %s...", url);
		return get!(HTTP, ubyte)(url, conn);
	} else version (Have_vibe_d_http) {
		import vibe.http.client : HTTPClient;
		import vibe.inet.urltransfer;
		import vibe.stream.operations;
		HTTPClient.setUserAgentString(dubUserAgent());
		ubyte[] ret;
		vibe.inet.urltransfer.download(url, (scope input) { ret = input.readAll(); });
		return ret;
	} else assert(false);
}
/// ditto
private ubyte[] download(URL url, uint timeout = 8)
{
	return download(url.toString(), timeout);
}

/**
	Downloads a file from the specified URL with retry logic.

	Downloads a file from the specified URL with up to n tries on failure
	Throws: `Exception` if the download failed or `HTTPStatusException` after the nth retry or
	on "unrecoverable failures" such as 404 not found
	Otherwise might throw anything else that `download` throws.
	See_Also: download

	The download times out if a connection cannot be established within
	`timeout` ms, or if the average transfer rate drops below 10 bytes / s for
	more than `timeout` seconds.  Pass `0` as `timeout` to disable both timeout
	mechanisms.

	Note: Timeouts are only implemented when curl is used (DubUseCurl).
**/
void retryDownload(URL url, NativePath filename, size_t retryCount = 3, uint timeout = 8)
{
	foreach(i; 0..retryCount) {
		version(DubUseCurl) {
			try {
				download(url, filename, timeout);
				return;
			}
			catch(HTTPStatusException e) {
				if (e.status == 404) throw e;
				else {
					logDebug("Failed to download %s (Attempt %s of %s)", url, i + 1, retryCount);
					if (i == retryCount - 1) throw e;
					else continue;
				}
			}
			catch(CurlException e) {
                import std.algorithm : startsWith;
                if (e.msg.startsWith("Failed to load curl"))
                    throw e;
                logDebug("Failed to download %s (Attempt %s of %s)", url, i + 1, retryCount);
                if (i == retryCount - 1) throw e;
                continue;
            }
		}
		else
		{
			try {
				download(url, filename);
				return;
			}
			catch(HTTPStatusException e) {
				if (e.status == 404) throw e;
				else {
					logDebug("Failed to download %s (Attempt %s of %s)", url, i + 1, retryCount);
					if (i == retryCount - 1) throw e;
					else continue;
				}
			}
		}
	}
	throw new Exception("Failed to download %s".format(url));
}

///ditto
ubyte[] retryDownload(URL url, size_t retryCount = 3, uint timeout = 8)
{
	foreach(i; 0..retryCount) {
		version(DubUseCurl) {
			try {
				return download(url, timeout);
			}
			catch(HTTPStatusException e) {
				if (e.status == 404) throw e;
				else {
					logDebug("Failed to download %s (Attempt %s of %s): %s",
						url, i + 1, retryCount, e.message);
					if (i == retryCount - 1) throw e;
					else continue;
				}
			}
			catch(CurlException e) {
                import std.algorithm : startsWith;
                if (e.msg.startsWith("Failed to load curl"))
                    throw e;
                logDebug("Failed to download %s (Attempt %s of %s): %s",
                    url, i + 1, retryCount, e.message);
                if (i == retryCount - 1) throw e;
                continue;
            }
		}
		else
		{
			try {
				return download(url);
			}
			catch(HTTPStatusException e) {
				if (e.status == 404) throw e;
				else {
					logDebug("Failed to download %s (Attempt %s of %s)", url, i + 1, retryCount);
					if (i == retryCount - 1) throw e;
					else continue;
				}
			}
		}
	}
	throw new Exception("Failed to download %s".format(url));
}

/// Returns the current DUB version in semantic version format
string getDUBVersion()
{
	import dub.version_;
	import std.array : split, join;
	// convert version string to valid SemVer format
	auto verstr = dubVersion;
	if (verstr.startsWith("v")) verstr = verstr[1 .. $];
	auto parts = verstr.split("-");
	if (parts.length >= 3) {
		// detect GIT commit suffix
		if (parts[$-1].length == 8 && parts[$-1][1 .. $].isHexNumber() && parts[$-2].isNumber())
			verstr = parts[0 .. $-2].join("-") ~ "+" ~ parts[$-2 .. $].join("-");
	}
	return verstr;
}


/**
	Get current executable's path if running as DUB executable,
	or find a DUB executable if DUB is used as a library.
	For the latter, the following locations are checked in order:
	$(UL
		$(LI current working directory)
		$(LI same directory as `compilerBinary` (if supplied))
		$(LI all components of the `$PATH` variable)
	)
	Params:
		compilerBinary = optional path to a D compiler executable, used to locate DUB executable
	Returns:
		The path to a valid DUB executable
	Throws:
		an Exception if no valid DUB executable is found
*/
public NativePath getDUBExePath(in string compilerBinary=null)
{
	version(DubApplication) {
		import std.file : thisExePath;
		return NativePath(thisExePath());
	}
	else {
		// this must be dub as a library
		import std.algorithm : filter, map, splitter;
		import std.array : array;
		import std.file : exists, getcwd;
		import std.path : chainPath, dirName;
		import std.range : chain, only, take;
		import std.process : environment;

		version(Windows) {
			enum exeName = "dub.exe";
			enum pathSep = ';';
		}
		else {
			enum exeName = "dub";
			enum pathSep = ':';
		}

		auto dubLocs = only(
			getcwd().chainPath(exeName),
			compilerBinary.dirName.chainPath(exeName),
		)
		.take(compilerBinary.length ? 2 : 1)
		.chain(
			environment.get("PATH", "")
				.splitter(pathSep)
				.map!(p => p.chainPath(exeName))
		)
		.filter!exists;

		enforce(!dubLocs.empty, "Could not find DUB executable");
		return NativePath(dubLocs.front.array);
	}
}


/// Environment variables whose presence marks a CI environment
private immutable ciEnvironmentVariables = [
	"DUB_NO_DOWNLOAD_STATS", "CI", "GITHUB_ACTIONS", "GITLAB_CI",
	"BUILDKITE", "TRAVIS", "CIRCLECI", "APPVEYOR", "TF_BUILD",
	"JENKINS_URL", "BITBUCKET_BUILD_NUMBER",
];

/**
	Determines whether DUB is running inside a CI environment.

	Returns `true` if one of the environment variables commonly set by CI
	services is present, or if `DUB_NO_DOWNLOAD_STATS` is set to explicitly
	opt out of the registry download statistics.
*/
bool isCIEnvironment()
{
	foreach (v; ciEnvironmentVariables)
		if (v in environment)
			return true;
	return false;
}

/**
	Returns the User-Agent string sent with every HTTP request.

	Requests made from a CI environment are tagged with `; ci`, so that the
	registry can exclude them from the download statistics.
*/
string dubUserAgent()
{
	version (DubUseCurl) enum backend = "std.net.curl";
	else enum backend = "vibe.d";
	return "dub/" ~ getDUBVersion() ~ " (" ~ backend ~ (isCIEnvironment() ? "; ci" : "")
		~ "; +https://github.com/rejectedsoftware/dub)";
}

unittest
{
	string[string] saved;
	foreach (v; ciEnvironmentVariables) {
		if (auto val = environment.get(v)) saved[v] = val;
		environment.remove(v);
	}
	scope (exit) {
		foreach (v; ciEnvironmentVariables) environment.remove(v);
		foreach (k, val; saved) environment[k] = val;
	}

	assert(!isCIEnvironment());
	assert(dubUserAgent().startsWith("dub/"));
	assert(!dubUserAgent().canFind("; ci"));

	environment["GITHUB_ACTIONS"] = "true";
	assert(isCIEnvironment());
	assert(dubUserAgent().canFind("; ci;"));
	environment.remove("GITHUB_ACTIONS");

	environment["DUB_NO_DOWNLOAD_STATS"] = "1";
	assert(isCIEnvironment());
}

version(DubUseCurl) {
	void setupHTTPClient(ref HTTP conn, uint timeout)
	{
		static if( is(typeof(&conn.verifyPeer)) )
			conn.verifyPeer = false;

		auto proxy = environment.get("http_proxy", null);
		if (proxy.length) conn.proxy = proxy;

		auto noProxy = environment.get("no_proxy", null);
		if (noProxy.length) conn.handle.set(CurlOption.noproxy, noProxy);

		conn.handle.set(CurlOption.encoding, "");
		if (timeout) {
			// connection (TLS+TCP) times out after 8s
			conn.handle.set(CurlOption.connecttimeout, timeout);
			// transfers time out after 8s below 10 byte/s
			conn.handle.set(CurlOption.low_speed_limit, 10);
			conn.handle.set(CurlOption.low_speed_time, timeout);
		}

		conn.addRequestHeader("User-Agent", dubUserAgent());

		enum CURL_NETRC_OPTIONAL = 1;
		conn.handle.set(CurlOption.netrc, CURL_NETRC_OPTIONAL);
	}
}

private string stripUTF8Bom(string str)
{
	if( str.length >= 3 && str[0 .. 3] == [0xEF, 0xBB, 0xBF] )
		return str[3 ..$];
	return str;
}

private bool isNumber(string str) {
	foreach (ch; str)
		switch (ch) {
			case '0': .. case '9': break;
			default: return false;
		}
	return true;
}

private bool isHexNumber(string str) {
	foreach (ch; str)
		switch (ch) {
			case '0': .. case '9': break;
			case 'a': .. case 'f': break;
			case 'A': .. case 'F': break;
			default: return false;
		}
	return true;
}

/**
	Get the closest match of $(D input) in the $(D array), where $(D distance)
	is the maximum levenshtein distance allowed between the compared strings.
	Returns $(D null) if no closest match is found.
*/
string getClosestMatch(string[] array, string input, size_t distance)
{
	import std.algorithm : countUntil, map, levenshteinDistance;
	import std.uni : toUpper;

	auto distMap = array.map!(elem =>
		levenshteinDistance!((a, b) => toUpper(a) == toUpper(b))(elem, input));
	auto idx = distMap.countUntil!(a => a <= distance);
	return (idx == -1) ? null : array[idx];
}

/**
	Searches for close matches to input in range. R must be a range of strings
	Note: Sorts the strings range. Use std.range.indexed to avoid this...
  */
auto fuzzySearch(R)(R strings, string input){
	import std.algorithm : levenshteinDistance, schwartzSort, partition3;
	import std.traits : isSomeString;
	import std.range : ElementType;

	static assert(isSomeString!(ElementType!R), "Cannot call fuzzy search on non string rang");
	immutable threshold = input.length / 4;
	return strings.partition3!((a, b) => a.length + threshold < b.length)(input)[1]
			.schwartzSort!(p => levenshteinDistance(input.toUpper, p.toUpper));
}

/**
	If T is a bitfield-style enum, this function returns a string range
	listing the names of all members included in the given value.

	Example:
	---------
	enum Bits {
		none = 0,
		a = 1<<0,
		b = 1<<1,
		c = 1<<2,
		a_c = a | c,
	}

	assert( bitFieldNames(Bits.none).equals(["none"]) );
	assert( bitFieldNames(Bits.a).equals(["a"]) );
	assert( bitFieldNames(Bits.a_c).equals(["a", "c", "a_c"]) );
	---------
  */
auto bitFieldNames(T)(T value) if(is(T==enum) && isIntegral!T)
{
	import std.algorithm : filter, map;
	import std.conv : to;
	import std.traits : EnumMembers;

	return [ EnumMembers!(T) ]
		.filter!(member => member==0? value==0 : (value & member) == member)
		.map!(member => to!string(member));
}


bool isIdentChar(dchar ch)
{
	import std.ascii : isAlphaNum;
	return isAlphaNum(ch) || ch == '_';
}

string stripDlangSpecialChars(string s)
{
	import std.array : appender;
	auto ret = appender!string();
	foreach(ch; s)
		ret.put(isIdentChar(ch) ? ch : '_');
	return ret.data;
}

string determineModuleName(BuildSettings settings, NativePath file, NativePath base_path)
{
	import std.algorithm : map;
	import std.array : array;
	import std.range : walkLength, chain;

	assert(base_path.absolute);
	if (!file.absolute) file = base_path ~ file;

	size_t path_skip = 0;
	foreach (ipath; chain(settings.importPaths, settings.cImportPaths).map!(p => NativePath(p))) {
		if (!ipath.absolute) ipath = base_path ~ ipath;
		assert(!ipath.empty);
		if (file.startsWith(ipath) && ipath.bySegment.walkLength > path_skip)
			path_skip = ipath.bySegment.walkLength;
	}

	auto mpath = file.bySegment.array[path_skip .. $];
	auto ret = appender!string;

	//search for module keyword in file
	string moduleName = getModuleNameFromFile(file.to!string);

	if(moduleName.length) {
		assert(moduleName.length > 0, "Wasn't this module name already checked? what");
		return moduleName;
	}

	//create module name from path
	if (path_skip == 0)
	{
		import std.path;
		ret ~= mpath[$-1].name.baseName(".d");
	}
	else
	{
		foreach (i; 0 .. mpath.length) {
			import std.path;
			auto p = mpath[i].name;
			if (p == "package.d") break ;
			if (ret.data.length > 0) ret ~= ".";
			if (i+1 < mpath.length) ret ~= p;
			else ret ~= p.baseName(".d");
		}
	}

	assert(ret.data.length > 0, "A module name was expected to be computed, and none was.");
	return ret.data;
}

/**
 * Reads a module declaration at the beginning of D source.
 * Returns the qualified name, or null if no declaration is found.
 */
string getModuleNameFromContent(string content) {
	import std.ascii : isAlpha, isDigit, isWhite;
	import std.algorithm : find, findSkip, skipOver, startsWith;
	import std.string : indexOf;

	static bool endOfLine(dchar c) {
		return c == '\r' || c == '\n' || c == '\u2028' || c == '\u2029';
	}

	static bool identifierStart(dchar c) {
		return isAlpha(c) || c == '_' || (c >= 0x80 && !endOfLine(c));
	}

	// The opening delimiter has already been consumed.
	void skipNested(string open, string close) {
		size_t depth = 1;
		while (depth && content.length) {
			if (content.skipOver(open)) ++depth;
			else if (content.skipOver(close)) --depth;
			else content.popFront();
		}
	}

	// q"..." uses paired brackets, a heredoc identifier, or a single delimiter.
	bool skipDelimitedString() {
		import std.uni : unicode;
		if (!content.length) return false;
		auto rest = content;
		dchar delimiter = content.front;
		content.popFront();
		auto bracket = "([{<".indexOf(delimiter);
		if (bracket >= 0) {
			skipNested(rest[0 .. 1], ")]}>"[bracket .. bracket + 1]);
		} else if (delimiter == '_' || delimiter in unicode.XID_Start) {
			content = content.find!endOfLine;
			auto terminator = rest[0 .. $ - content.length] ~ '"';
			while (content.length) {
				content.popFront();
				if (content.skipOver(terminator)) return true;
				content = content.find!endOfLine;
			}
			return false;
		} else {
			content = content.find(delimiter);
			if (!content.length) return false;
			content.popFront();
		}
		return content.skipOver("\"");
	}

	// Consume a single token so parentheses and keywords inside attribute
	// arguments (including comments and literals) do not end the header.
	string nextToken() {
		bool skipBalancedTokens(string open, string close) {
			size_t depth = 1;
			while (depth) {
				auto token = nextToken();
				if (!token.length) return false;
				if (token == open) ++depth;
				if (token == close) --depth;
			}
			return true;
		}

		while (content.length) {
			auto start = content;
			dchar c = content.front;
			content.popFront();
			if (isWhite(c) || endOfLine(c)) continue;
			if (start.startsWith("//") || c == '#') {
				content = content.find!endOfLine;
				continue;
			}
			if (c == '/' && content.skipOver("*")) {
				if (!content.findSkip("*/")) return null;
				continue;
			}
			if (c == '/' && content.skipOver("+")) {
				skipNested("/+", "+/");
				continue;
			}

			bool interpolated = c == 'i' && (content.startsWith("\"") || content.startsWith("`"));
			if ((c == 'q' && content.skipOver("{")) || (c == 'i' && content.skipOver("q{"))) {
				if (!skipBalancedTokens("{", "}")) return null;
			} else if (c == 'q' && content.skipOver("\"")) {
				if (!skipDelimitedString()) return null;
			} else if (interpolated || c == '"' || c == '\'' || c == '`' || (c == 'r' && content.startsWith("\""))) {
				bool raw = c == '`' || c == 'r';
				if (interpolated || c == 'r') {
					c = content[0];
					raw = raw || c == '`';
					content = content[1 .. $];
				}
				while (content.length) {
					char ch = content[0];
					content = content[1 .. $];
					if (ch == c) break;
					if (interpolated && ch == '$' && content.skipOver("(")) {
						if (!skipBalancedTokens("(", ")")) return null;
					}
					if (!raw && ch == '\\' && content.length) content = content[1 .. $];
				}
			} else if (identifierStart(c) || isDigit(c)) {
				while (content.length && (identifierStart(content.front) || isDigit(content.front)))
					content.popFront();
			}
			return start[0 .. $ - content.length];
		}
		return null;
	}

	content.skipOver("\xEF\xBB\xBF");
	auto token = nextToken();
	if (token == "deprecated" || token == "@") {
		size_t depth;
		while (token.length && (depth || token != "module")) {
			if (!depth && (token == ";" || token == "{")) return null;
			if (token == "(") ++depth;
			if (token == ")" && depth) --depth;
			token = nextToken();
		}
	}
	if (token != "module") return null;

	auto name = appender!string;
	for (;;) {
		token = nextToken();
		if (!token.length || !identifierStart(token[0])) return null;
		name.put(token);
		token = nextToken();
		if (token != ".") break;
		name.put('.');
	}
	// A module edition, when present, follows the name.
	if (token.length && isDigit(token[0])) token = nextToken();
	return token == ";" ? name.data : null;
}

unittest {
	assert(getModuleNameFromContent("module outer . inner;") == "outer.inner");
	assert(getModuleNameFromContent("module outer/+ split +/.inner;") == "outer.inner");
	assert(getModuleNameFromContent(q{deprecated("use module imaginary; instead") module outer.inner;}) == "outer.inner");
	assert(getModuleNameFromContent(q{enum description = "module imaginary;";}) is null);
	assert(getModuleNameFromContent(q{@(")") module outer.inner;}) == "outer.inner");
	assert(getModuleNameFromContent(`@(__traits(compiles, i"$( "))) ;" )")) module declared;`) == "declared");
	assert(getModuleNameFromContent("@(i`$( (`))) ;` /+ ) +/) )`) module declared;") == "declared");
	assert(getModuleNameFromContent(`@(iq{ ) ; $(i"$(1)") }) module declared;`) == "declared");
	assert(getModuleNameFromContent(`@(i"\$(literal") module declared;`) == "declared");
	assert(getModuleNameFromContent("/+ café /+ λ +/ +/ module outer.inner;") == "outer.inner");
	assert(getModuleNameFromContent("// module fake;\u2028module outer.inner;") == "outer.inner");
	assert(getModuleNameFromContent("module outer.") is null);
	assert(getModuleNameFromContent("moduleName = 1;") is null);
	assert(getModuleNameFromContent(q{deprecated(q"[a " ) [b] ]") module foo;}) == "foo");
	assert(getModuleNameFromContent(q{deprecated(q{ "module bad;" }) module foo;}) == "foo");
	assert(getModuleNameFromContent("deprecated(q\"END\n) module bad;\nEND\") module foo;") == "foo");
	assert(getModuleNameFromContent("@(q\"℘\nembedded ℘ is text\n℘\") module declared;") == "declared");
	assert(getModuleNameFromContent("@(q\"-))) ;-\") module declared;") == "declared");
	assert(getModuleNameFromContent("\uFEFF#!dmd -run\n#line 2 \"module fake;\"\nmodule foo;") == "foo");
}

unittest {
	assert(getModuleNameFromContent("") == "");
	assert(getModuleNameFromContent("module myPackage.myModule;") == "myPackage.myModule", getModuleNameFromContent("module myPackage.myModule;"));
	assert(getModuleNameFromContent("module \t\n myPackage.myModule \t\r\n;") == "myPackage.myModule");
	assert(getModuleNameFromContent("// foo\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("/*\nfoo\n*/\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("/+\nfoo\n+/\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("/***\nfoo\n***/\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("/+++\nfoo\n+++/\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("// module foo;\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("/* module foo; */\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("/+ module foo; +/\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("/+ /+ module foo; +/ +/\nmodule bar;") == "bar");
	assert(getModuleNameFromContent("// module foo;\nmodule bar; // module foo;") == "bar");

	assert(getModuleNameFromContent("// module foo;\nmodule// module foo;\nbar//module foo;\n;// module foo;") == "bar");

	assert(getModuleNameFromContent("/* module foo; */\nmodule/*module foo;*/bar/*module foo;*/;") == "bar", getModuleNameFromContent("/* module foo; */\nmodule/*module foo;*/bar/*module foo;*/;"));
	assert(getModuleNameFromContent("/+ /+ module foo; +/ module foo; +/ module bar;") == "bar");
	assert(getModuleNameFromContent("/+ /+ module foo; +/ module foo; +/ module bar/++/;") == "bar");
	assert(getModuleNameFromContent("/*\nmodule sometest;\n*/\n\nmodule fakemath;\n") == "fakemath");
	assert(getModuleNameFromContent("module foo_bar;") == "foo_bar");
	assert(getModuleNameFromContent("module _foo_bar;") == "_foo_bar");
	assert(getModuleNameFromContent("/++ ++/\nmodule foo;") == "foo");
	assert(getModuleNameFromContent("module pokémon;") == "pokémon");
	assert(getModuleNameFromContent("module éclair;") == "éclair");
	assert(getModuleNameFromContent("/** module foo*/ module bar;") == "bar");
	assert(getModuleNameFromContent("/* / module foo*/ module bar;") == "bar");

	assert(getModuleNameFromContent("module modules.foo;") == "modules.foo");
}

/**
 * Search for module keyword in file
 */
string getModuleNameFromFile(string filePath) {
	if (!filePath.exists)
	{
		return null;
	}
	string fileContent = filePath.readText;

	logDiagnostic("Get module name from path: %s", filePath);
	return getModuleNameFromContent(fileContent);
}

/**
 * Compare two instances of the same type for equality,
 * providing a rich error message on failure.
 *
 * This function will recurse into composite types (struct, AA, arrays)
 * and compare element / member wise, taking opEquals into account,
 * to provide the most accurate reason why comparison failed.
 */
void deepCompare (T) (
	in T result, in T expected, string file = __FILE__, size_t line = __LINE__)
{
	deepCompareImpl!T(result, expected, T.stringof, file, line);
}

void deepCompareImpl (T) (
	in T result, in T expected, string path, string file, size_t line)
{
	static if (is(T == struct) && !is(typeof(T.init.opEquals(T.init)) : bool))
	{
		static foreach (idx; 0 .. T.tupleof.length)
			deepCompareImpl(result.tupleof[idx], expected.tupleof[idx],
							format("%s.%s", path, __traits(identifier, T.tupleof[idx])),
							file, line);
	}
	else static if (is(T : KeyT[ValueT], KeyT, ValueT))
	{
		if (result.length != expected.length)
			throw new Exception(
				format("%s: AA has different number of entries (%s != %s): %s != %s",
					   path, result.length, expected.length, result, expected),
				file, line);
		foreach (key, value; expected)
		{
			if (auto ptr = key in result)
				deepCompareImpl(*ptr, value, format("%s[%s]", path, key), file, line);
			else
				throw new Exception(
					format("Expected key %s[%s] not present in result. %s != %s",
						   path, key, result, expected), file, line);
		}
	}
	else if (result != expected) {
		static if (is(T == struct) && is(typeof(T.init.opEquals(T.init)) : bool))
			path ~= ".opEquals";
		throw new Exception(
			format("%s: result != expected: %s != %s", path, result, expected),
			file, line);
	}
}

/** Filters a forward range with the given predicate and returns a prefix range.

	This function filters elements in-place, as opposed to returning a new
	range. This can be particularly useful when working with arrays, as this
	does not require any memory allocations.

	This function guarantees that `pred` is called exactly once per element and
	deterministically destroys any elements for which `pred` returns `false`.
*/
auto filterInPlace(alias pred, R)(R elems)
	if (isForwardRange!R)
{
	import std.algorithm.mutation : move;

	R telems = elems.save;
	bool any_removed = false;
	size_t nret = 0;
	foreach (ref el; elems.save) {
		if (pred(el)) {
			if (any_removed) move(el, telems.front);
			telems.popFront();
			nret++;
		} else any_removed = true;
	}
	return elems.takeExactly(nret);
}

///
unittest {
	int[] arr = [1, 2, 3, 4, 5, 6, 7, 8];

	arr = arr.filterInPlace!(e => e % 2 == 0);
	assert(arr == [2, 4, 6, 8]);

	arr = arr.filterInPlace!(e => e < 5);
	assert(arr == [2, 4]);
}

/**
	Determines how much of a glob pattern is a plain path.

	Brackets and braces are valid in file names, so a path component containing
	them is taken literally if it exists under exactly that name. Components
	containing `*` or `?` are always treated as globs.

	Params:
		pattern = absolute path or path relative to `base`, may contain globs
		base = directory that relative patterns refer to

	Returns:
		The index of the directory separator in front of the first component
		that needs to be matched as a glob (`0` if that is the first component
		of a relative path), or `pattern.length` if there is no such component.
*/
package(dub) size_t literalPrefixLength(string pattern, string base)
{
	import std.path : buildPath, isDirSeparator;
	import std.string : indexOfAny;

	size_t start = 0; // start of the current component
	while (start < pattern.length) {
		size_t end = start;
		while (end < pattern.length && !isDirSeparator(pattern[end])) end++;

		const component = pattern[start .. end];
		if (component.indexOfAny("*?") >= 0 ||
			(component.indexOfAny("[{") >= 0 && !exists(buildPath(base, pattern[0 .. end]))))
			return start ? start - 1 : 0;
		start = end + 1;
	}
	return pattern.length;
}

/**
	A glob pattern whose first `prefixLength` characters are a plain path
	(see `literalPrefixLength`).

	After the first glob it is unknown which directories will be searched, so
	later components with brackets or braces match both as a glob and as a
	literal name.
*/
package(dub) struct PathGlob
{
	private string prefix;
	private string pattern;
	private string[] literalVariants; // to be matched against maskBrackets(path)

	this(string pattern, size_t prefixLength)
	{
		this.prefix = pattern[0 .. prefixLength];
		this.pattern = pattern[prefixLength .. $];
		this.literalVariants = makeLiteralVariants(this.pattern);
	}

	bool matches(string path) const
	{
		import std.algorithm : any;
		import std.path : filenameCmp, globMatch, isDirSeparator;

		if (prefix.length) {
			if (path.length <= prefix.length || !isDirSeparator(path[prefix.length])
				|| filenameCmp(path[0 .. prefix.length], prefix) != 0)
				return false;
			path = path[prefix.length .. $];
		}
		if (globMatch(path, pattern))
			return true;
		if (!literalVariants.length)
			return false;
		const masked = maskBrackets(path);
		return literalVariants.any!(v => globMatch(masked, v));
	}

	private static string[] makeLiteralVariants(string rest)
	{
		import std.algorithm : balancedParens, map;
		import std.path : isDirSeparator;
		import std.string : indexOfAny;

		string[] variants = [""];
		bool first = true; // the first component is known not to exist literally
		size_t start = 0;
		while (start < rest.length) {
			size_t end = start;
			while (end < rest.length && !isDirSeparator(rest[end])) end++;
			const component = rest[start .. end];
			const next = end < rest.length ? end + 1 : end;
			const sep = rest[end .. next];

			auto extended = variants.map!(v => v ~ component ~ sep).array;
			// Unbalanced parts belong to a group that spans several components.
			if (!first && component.indexOfAny("*?") < 0 && component.indexOfAny("[{") >= 0
				&& component.balancedParens('[', ']', 0) && component.balancedParens('{', '}', 0))
				extended ~= variants.map!(v => v ~ maskBrackets(component).replace("{", "[{]") ~ sep).array;
			variants = extended;
			if (component.length) first = false;
			start = next;
		}
		return variants[1 .. $]; // the first one is the unchanged pattern
	}

	// `globMatch` can't express a literal `[` or `]`, so use placeholders.
	private static string maskBrackets(string name)
	{
		return name.replace("[", "\x01").replace("]", "\x02");
	}
}

// https://github.com/dlang/dub/issues/1947
unittest
{
	import std.path : absolutePath, buildPath;

	const base = buildPath("dub-test-1947", "[a] {b").absolutePath;
	mkdirRecurse(buildPath(base, "{c}"));
	scope (exit) rmdirRecurse("dub-test-1947");
	const file = buildPath(base, "{c}", "x[1].d");
	std.file.write(file, "");

	// existing names are literal
	assert(literalPrefixLength(file, base) == file.length);
	assert(literalPrefixLength(buildPath("{c}", "x[1].d"), base) == "{c}/x[1].d".length);
	assert(literalPrefixLength(buildPath(base, "missing.d"), base) == base.length + "/missing.d".length);

	// everything else is still a glob
	assert(literalPrefixLength("*.d", base) == 0);
	assert(literalPrefixLength(buildPath("{c}", "*.d"), base) == "{c}".length);
	foreach (glob; ["*.d", "y.{c,d}", "[xy].d", "?.d"]) {
		const pattern = buildPath(base, glob);
		const len = literalPrefixLength(pattern, base);
		assert(len == base.length);
		assert(PathGlob(pattern, len).matches(buildPath(base, "y.d")));
		assert(!PathGlob(pattern, len).matches(buildPath(base, "y.txt")));
		assert(!PathGlob(pattern, len).matches("y.d"));
	}

	// after a glob, brackets match both ways
	foreach (name; ["{2}", "[2]", "{[2]}"]) {
		const glob = PathGlob("*/" ~ name ~ "/[x]/{y,z}.d", 0);
		assert(glob.matches("1/2/x/y.d"));
		assert(glob.matches("1/" ~ name ~ "/x/z.d"));
		assert(glob.matches("1/" ~ name ~ "/[x]/y.d"));
		assert(glob.matches("1/" ~ name ~ "/[x]/{y,z}.d"));
		assert(!glob.matches("1/3/x/y.d"));
	}
	assert(PathGlob("*/[{]2}/x.d", 0).matches("1/{2}/x.d"));
	// groups may span several components
	assert(PathGlob("*/{a/x,b/y}.d", 0).matches("1/b/y.d"));
}
