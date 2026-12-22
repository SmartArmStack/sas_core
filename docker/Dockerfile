FROM murilomarinho/sas:jazzy
LABEL authors="murilomarinho"
SHELL ["/bin/bash", "-c"]
ENV BASH_ENV="/etc/bash_env"

RUN sudo apt-get update && sudo apt-get upgrade --with-new-pkgs -y

# Remove the legacy monolithic sas_core package shipped by the base image;
# it would otherwise shadow this thin wrapper.
RUN sudo apt-get remove -y ros-jazzy-sas-core

# Python bindings from PyPI (self-contained wheel, core statically linked).
# dqrobotics (python) is already present in the base image.
RUN python3 -m pip install --upgrade marinholab-sas-core --break-system-packages

# C++ core .deb, from the apt repository of the SmartArmStack.
RUN sudo apt-get install -y libmarinholab-sas-core

RUN mkdir -p /root/sas_core_devel/src/
COPY . /root/sas_core_devel/src/sas_core
