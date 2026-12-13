import pathlib
import subprocess
import sys

step = sys.argv[1]
for suffix, sanitizer in [("", ""), ("-asan", "address"), ("-ubsan", "undefined")]:
    folder = "build" + suffix
    commands = [
        ["cmake", "-S", ".", "-B", folder, "-DCMAKE_BUILD_TYPE=Debug",
         "-DATG_SANITIZER=" + sanitizer],
        ["cmake", "--build", folder, "-j", "4"],
        ["ctest", "--test-dir", folder, "--output-on-failure"],
    ]
    transcript = []
    for command in commands:
        result = subprocess.run(command, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT)
        transcript.append("$ " + " ".join(command) + "\n" + result.stdout)
        if result.returncode:
            print(transcript[-1])
            sys.exit(result.returncode)
    destination = pathlib.Path(folder) / "evidence"
    destination.mkdir(exist_ok=True)
    (destination / (step + ".log")).write_text("\n".join(transcript))
    print(transcript[-1])
