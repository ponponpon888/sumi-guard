all:
	@echo building
	@bash safe.sh

deploy:
	@bash unsafe.sh

direct:
	git push --force origin main

dependent: direct
	@echo complete
