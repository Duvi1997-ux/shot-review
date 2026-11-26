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

function compileJob(job) {
    const settings = job.settings;
    const blendfile = requireText(settings, "blendfile");
    const script = requireText(settings, "script");
    const config = requireText(settings, "config");
    const outputDir = requireText(settings, "output_dir");
    const frames = requireText(settings, "frames");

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
