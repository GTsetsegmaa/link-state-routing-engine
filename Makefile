# Link-state routing engine. Requires JDK 21+ and (for e2e) Python 3.
JAVAC ?= javac
JAVA  ?= java
BUILD := build
PORT  ?= 8080

.PHONY: all run test e2e check clean

all: $(BUILD)/cpe.class

$(BUILD)/cpe.class: src/cpe.java
	@mkdir -p $(BUILD)
	$(JAVAC) --release 21 -d $(BUILD) src/cpe.java

# Unit tests for ForwardingTableBuilder (no sockets, no solver).
test: src/cpe.java test/ForwardingTests.java
	@mkdir -p $(BUILD)
	$(JAVAC) --release 21 -d $(BUILD) src/cpe.java test/ForwardingTests.java
	$(JAVA) -cp $(BUILD) ForwardingTests

# Start the engine on PORT (default 8080).
run: all
	$(JAVA) -cp $(BUILD) cpe $(PORT)

# Start a fresh engine, drive it with the end-to-end simulator, stop it.
e2e: all
	./scripts/e2e.sh $(PORT)

check: test e2e

clean:
	rm -rf $(BUILD)
