# The software factory's process template

`process.yaml` is the file `modules/software-factory/process.yaml` of the Qory harness
(`Apiary.Harnesses.Qory.git/0`) at commit fa823190f32645f17133c5a94f1f12fd07c157db,
unchanged: the output of
`git show fa823190f32645f17133c5a94f1f12fd07c157db:modules/software-factory/process.yaml`.
The JSON Schema of each custom artifact type is inside the file, in `artifact_types`.

`test/apiary/harnesses/software_factory_template_test.exs` runs the checks of a new
workspace on it. To check a later commit, replace the file with that commit's and write
that commit in this file.
