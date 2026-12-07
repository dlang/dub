module checks;

// This member shares its name with the child module checks.lib.
enum lib = 1;

unittest
{
	import core.stdc.stdio : puts;
	puts("PACKAGE_TEST_WAS_RUN");
}
