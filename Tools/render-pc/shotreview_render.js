// Shot Review: render a Blender scene with Shot Review's render_shot.py.
// Installed on the render PC next to flamenco-manager.exe, in scripts\.
// The job type name comes from the file name: shotreview_render.js -> shotreview-render.

const JOB_TYPE = {
    label: "Shot Review Render",
    description: "Renders frames of a Blender scene with Shot Review's own render script.",
    settings: [
        { key: "blendfile", type: "string", description: "Path of the .blend file on the render PC" },
        { key: "script", type: "string", description: "Path of render_shot.py on the render PC" },
        { key: "config", type: "string", description: "Path of the render config JSON on the render PC" },
        { key: "output_dir", type: "string", description: "Folder the frames are written to" },
        { key: "frames", type: "string", description: "Frames to render, like 1-48 or 1,3-4" },
        { key: "factory_startup", type: "bool", description: "Start Blender without the user's preferences" },
        { key: "script_version", type: "int32", default: 1, visible: "hidden" },
    ],
};

function requireText(settings, key) {
    const value = settings[key];
    if (typeof value !== "string" || value.trim() === "") {
        throw "Shot Review Render needs the setting '" + key + "', but it is empty.";
    }
    return value;
}

// Anyone who can reach the Manager can submit a job of this type, so it only runs Shot Review's own files:
// the scene, script and config of one Shot Review upload, writing into that render's own frames folder.
const UUID = "[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}";
// {jobs}/shotreview/<uuid>, with the "-xxxx" Shaman may add when the name is taken.
const CHECKOUT = new RegExp("^\\{jobs\\}/shotreview/(" + UUID + ")(?:-[A-Za-z0-9]{1,32})?$");
const OUTPUT_DIR = new RegExp("^(.+)[\\\\/]shotreview[\\\\/](" + UUID + ")-[0-9]+$");
// The same rule as the cleanup job's renders_root (and Shot Review's settings).
const RENDERS_ROOT = /^[A-Za-z]:[\\\/][A-Za-z0-9 _.\-\\\/]*$/;
const FRAMES = /^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$/;

function hasParentFolder(path) {
    return path.split(/[\\\/]/).indexOf("..") >= 0;
}

function checkSettings(blendfile, script, config, outputDir, frames) {
    [blendfile, script, config, outputDir].forEach(function (path) {
        if (hasParentFolder(path)) {
            throw "Shot Review Render refuses the path '" + path + "': it must not contain a '..' folder.";
        }
    });
    const slash = blendfile.indexOf("/", "{jobs}/shotreview/".length);
    const checkout = slash < 0 ? "" : blendfile.substring(0, slash);
    const match = CHECKOUT.exec(checkout);
    if (!match || blendfile.length <= slash + 1) {
        throw "Shot Review Render only renders scenes that Shot Review uploaded (a file in {jobs}/shotreview/<id>/), not '" + blendfile + "'.";
    }
    if (script !== checkout + "/_shotreview/render_shot.py") {
        throw "Shot Review Render only runs Shot Review's own render script, " + checkout + "/_shotreview/render_shot.py.";
    }
    if (config !== checkout + "/_shotreview/config.json") {
        throw "Shot Review Render only reads Shot Review's own settings file, " + checkout + "/_shotreview/config.json.";
    }
    const output = OUTPUT_DIR.exec(outputDir);
    if (!output || output[2].toLowerCase() !== match[1].toLowerCase() || !RENDERS_ROOT.test(output[1])) {
        throw "Shot Review Render only writes to <renders folder>/shotreview/<id>-<number> for the same upload, not '" + outputDir + "'.";
    }
    if (!FRAMES.test(frames)) {
        throw "Shot Review Render needs frames like 1-48 or 1,3-4, not '" + frames + "'.";
    }
}

function compileJob(job) {
    const settings = job.settings;
    const blendfile = requireText(settings, "blendfile");
    const script = requireText(settings, "script");
    const config = requireText(settings, "config");
    const outputDir = requireText(settings, "output_dir");
    const frames = requireText(settings, "frames");
    checkSettings(blendfile, script, config, outputDir, frames);

    const task = author.Task("render", "blender");
    task.addCommand(author.Command("blender-render", {
        exe: "{blender}",
        exeArgs: "{blenderArgs}",
        argsBefore: settings.factory_startup === true ? ["--factory-startup"] : [],
        blendfile: blendfile,
        args: [
            "--python", script,
            "--",
            "--config", config,
            "--output-dir", outputDir,
            "--frames", frames,
        ],
    }, frameCount(frames)));
    job.addTask(task);
}
