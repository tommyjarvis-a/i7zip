#!/usr/bin/env python3
"""Generate the Finder Quick Action bundles in packaging/QuickActions/.

Each .workflow is an Automator "service" with one Run Shell Script action.
The script writes the selected paths (NUL-separated) to a private temp file
and hands it to i7zip with `open -b com.tommyjarvis.i7zip i7zip://<verb>?list=<file>`.
Run on any machine with Python 3; the output is committed.
"""
import os, plistlib, shutil, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "QuickActions")

SCRIPT = r'''# i7zip Quick Action ({verb}). Paths go through a private temp file, not argv.
list="$(/usr/bin/mktemp -t i7zip-qa)" || exit 1
for f in "$@"; do printf '%s\0' "$f" >> "$list"; done
/usr/bin/open -b com.tommyjarvis.i7zip "i7zip://{verb}?list=$list"
'''

ARCHIVE_UTIS = [
    "public.archive", "public.zip-archive", "org.7-zip.7-zip-archive", "com.rarlab.rar-archive",
    "public.tar-archive", "org.gnu.gnu-zip-archive", "org.gnu.gnu-zip-tar-archive", "public.bzip2-archive",
    "org.tukaani.xz-archive", "public.iso-image", "com.apple.disk-image-udif",
]

def wflow(verb):
    # Stable UUIDs so regenerating doesn't churn the files.
    action_uuid, in_uuid, out_uuid = (str(uuid.uuid5(uuid.NAMESPACE_URL, f"i7zip-{verb}-{n}")).upper() for n in range(3))
    return {
        "AMApplicationBuild": "523",
        "AMApplicationVersion": "2.10",
        "AMDocumentVersion": "2",
        "actions": [{
            "action": {
                "AMAccepts": {"Container": "List", "Optional": True, "Types": ["com.apple.cocoa.string"]},
                "AMActionVersion": "2.0.3",
                "AMApplication": ["Automator"],
                "AMParameterProperties": {"COMMAND_STRING": {}, "CheckedForUserDefaultShell": {}, "inputMethod": {}, "shell": {}, "source": {}},
                "AMProvides": {"Container": "List", "Types": ["com.apple.cocoa.string"]},
                "ActionBundlePath": "/System/Library/Automator/Run Shell Script.action",
                "ActionName": "Run Shell Script",
                "ActionParameters": {
                    "COMMAND_STRING": SCRIPT.format(verb=verb),
                    "CheckedForUserDefaultShell": True,
                    "inputMethod": 1,  # pass input as arguments
                    "shell": "/bin/zsh",
                    "source": "",
                },
                "BundleIdentifier": "com.apple.RunShellScript",
                "CFBundleVersion": "2.0.3",
                "CanShowSelectedItemsWhenRun": False,
                "CanShowWhenRun": True,
                "Category": ["AMCategoryUtilities"],
                "Class Name": "RunShellScriptAction",
                "InputUUID": in_uuid,
                "Keywords": ["Shell", "Script", "Command", "Run", "Unix"],
                "OutputUUID": out_uuid,
                "UUID": action_uuid,
                "UnlocalizedApplications": ["Automator"],
                "arguments": {
                    "0": {"default value": 0, "name": "inputMethod", "required": "0", "type": "0", "uuid": "0"},
                    "1": {"default value": False, "name": "CheckedForUserDefaultShell", "required": "0", "type": "0", "uuid": "1"},
                    "2": {"default value": "", "name": "source", "required": "0", "type": "0", "uuid": "2"},
                    "3": {"default value": "", "name": "COMMAND_STRING", "required": "0", "type": "0", "uuid": "3"},
                    "4": {"default value": "/bin/sh", "name": "shell", "required": "0", "type": "0", "uuid": "4"},
                },
                "isViewVisible": 1,
                "location": "309.000000:305.000000",
                "nibPath": "/System/Library/Automator/Run Shell Script.action/Contents/Resources/Base.lproj/main.nib",
            },
            "isViewVisible": 1,
        }],
        "connectors": {},
        "workflowMetaData": {
            "applicationBundleIDsByPath": {},
            "applicationPaths": [],
            "inputTypeIdentifier": "com.apple.Automator.fileSystemObject",
            "outputTypeIdentifier": "com.apple.Automator.nothing",
            "presentationMode": 15,
            "processesInput": False,
            "serviceApplicationBundleID": "com.apple.finder",
            "serviceApplicationPath": "/System/Library/CoreServices/Finder.app",
            "serviceInputTypeIdentifier": "com.apple.Automator.fileSystemObject",
            "serviceOutputTypeIdentifier": "com.apple.Automator.nothing",
            "serviceProcessesInput": False,
            "systemImageName": "NSActionTemplate",
            "useAutomaticInputType": False,
            "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
        },
    }

def info(title, types):
    return {
        "NSServices": [{
            "NSBackgroundColorName": "background",
            "NSIconName": "NSActionTemplate",
            "NSMenuItem": {"default": title},
            "NSMessage": "runWorkflowAsService",
            "NSRequiredContext": {"NSApplicationIdentifier": "com.apple.finder"},
            "NSSendFileTypes": types,
        }]
    }

def build(title, verb, types):
    bundle = os.path.join(OUT, f"{title}.workflow", "Contents")
    shutil.rmtree(os.path.dirname(bundle), ignore_errors=True)
    os.makedirs(bundle)
    with open(os.path.join(bundle, "Info.plist"), "wb") as f:
        plistlib.dump(info(title, types), f)
    with open(os.path.join(bundle, "document.wflow"), "wb") as f:
        plistlib.dump(wflow(verb), f)

os.makedirs(OUT, exist_ok=True)
build("Compress with i7zip", "compress", ["public.item"])
build("Extract with i7zip", "extract", ARCHIVE_UTIS)
print("wrote", sorted(os.listdir(OUT)))
