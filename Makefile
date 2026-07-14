.PHONY: test

test:
	bash -n bootstrap.sh install.sh uninstall.sh payload/select-transport tests/run.sh
	zsh -n payload/local-callback
	sh -n payload/remote-zed tests/helpers/mock-transport-ssh
	bash tests/run.sh
