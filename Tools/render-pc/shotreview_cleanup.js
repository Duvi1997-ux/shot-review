// Shot Review: delete one finished render folder from the render PC.
// Installed on the render PC next to flamenco-manager.exe, in scripts\.
// The job type name comes from the file name: shotreview_cleanup.js -> shotreview-cleanup.

const JOB_TYPE = {
    label: "Shot Review Cleanup",
    description: "Deletes one folder of rendered frames that Shot Review created.",
    settings: [
        { key: "renders_root", type: "string", description: "Renders folder on the render PC, like D:/Flamenco/renders" },
        { key: "folder", type: "string", description: "Name of the folder to delete inside shotreview" },
        { key: "script_version", type: "int32", default: 1, visible: "hidden" },
    ],
};

const SHOT_REVIEW_FOLDER = /^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}-[0-9]+$/;
const SPIKE_FOLDER = /^spike-[a-z0-9]+$/;
// Only a plain drive path: cmd treats , ; = (and & % ^ | < > ") specially, so nothing else is allowed.
// Shot Review's settings check the same rule.
const RENDERS_ROOT = /^[A-Za-z]:[\\\/][A-Za-z0-9 _.\-\\\/]*$/;

function compileJob(job) {
    if (process.platform != "windows") {
        throw "Shot Review Cleanup only runs on a Windows render PC.";
    }
    const settings = job.settings;

    const root = settings.renders_root;
    if (typeof root !== "string" || root.trim() === "") {
        throw "Shot Review Cleanup needs the setting 'renders_root', but it is empty.";
    }
    if (!RENDERS_ROOT.test(root)) {
        throw "The setting 'renders_root' must be a drive path with only letters, digits, spaces and _ . - / \\, like D:/Flamenco/renders.";
    }
    if (root.split(/[\\\/]/).indexOf("..") >= 0) {
        throw "The setting 'renders_root' must not contain a '..' folder.";
    }

    const folder = settings.folder;
    if (typeof folder !== "string" || folder === "") {
        throw "Shot Review Cleanup needs the setting 'folder', but it is empty.";
    }
    if (!SHOT_REVIEW_FOLDER.test(folder) && !SPIKE_FOLDER.test(folder)) {
        throw "The folder name '" + folder + "' is not one that Shot Review creates, so it will not be deleted.";
    }

    const target = (root.replace(/[\\\/]+$/, "") + "\\shotreview\\" + folder).replace(/\//g, "\\");

    const task = author.Task("cleanup", "misc");
    task.addCommand(author.Command("exec", {
        exe: "cmd.exe",
        // "if exist" makes a retry harmless when the folder is already gone.
        args: ["/c", "if", "exist", target, "rmdir", "/s", "/q", target],
    }));
    job.addTask(task);
}
