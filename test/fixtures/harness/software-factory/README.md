# The software factory's process template

`process.yaml` is the file `modules/software-factory/process.yaml` of the Qory harness
(`Apiary.Harnesses.Qory.git/0`) at commit c1d9beb79c6267fa737eca01a724e4e61a604db8,
unchanged: the output of
`git show c1d9beb79c6267fa737eca01a724e4e61a604db8:modules/software-factory/process.yaml`.
The JSON Schema of each custom artifact type is inside the file, in `artifact_types`.

`test/apiary/harnesses/software_factory_template_test.exs` runs the checks of a new
workspace on it. To check a later commit, replace the file with that commit's and write
that commit in this file.
