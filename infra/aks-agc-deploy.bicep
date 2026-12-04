targetScope = 'subscription'

param environmentName string = 'grpcdt'
param location string = 'swedencentral'
param resourceGroupName string = 'rg-grpcdt-aks'
param nodeResourceGroupName string = 'rg-grpcdt-aks-nodes'
param nodeVmSize string = 'Standard_D2ds_v5'
param deployerObjectId string
param testVmSshPublicKey string
param testVmSize string = 'Standard_B2s'

resource deploymentResourceGroup 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: resourceGroupName
  location: location
  tags: {
    application: 'grpc-datetime'
    environment: environmentName
    deployment: 'aks-agc'
  }
}

module infrastructure './aks-agc.bicep' = {
  name: 'grpc-datetime-aks-agc'
  scope: deploymentResourceGroup
  params: {
    environmentName: environmentName
    location: location
    nodeResourceGroupName: nodeResourceGroupName
    nodeVmSize: nodeVmSize
    deployerObjectId: deployerObjectId
    testVmSshPublicKey: testVmSshPublicKey
    testVmSize: testVmSize
  }
}

module nodeResourceGroupRbac './aks-agc-node-rbac.bicep' = {
  name: 'grpc-datetime-aks-node-rbac'
  scope: resourceGroup(subscription().subscriptionId, nodeResourceGroupName)
  params: {
    albControllerPrincipalId: infrastructure.outputs.albControllerPrincipalId
  }
}

output resourceGroupName string = deploymentResourceGroup.name
output nodeResourceGroupName string = nodeResourceGroupName
output aksClusterName string = infrastructure.outputs.aksClusterName
output containerRegistryName string = infrastructure.outputs.containerRegistryName
output containerRegistryLoginServer string = infrastructure.outputs.containerRegistryLoginServer
output albControllerIdentityName string = infrastructure.outputs.albControllerIdentityName
output albControllerClientId string = infrastructure.outputs.albControllerClientId
output applicationGatewayForContainersName string = infrastructure.outputs.applicationGatewayForContainersName
output applicationGatewayForContainersId string = infrastructure.outputs.applicationGatewayForContainersId
output frontendName string = infrastructure.outputs.frontendName
output frontendFqdn string = infrastructure.outputs.frontendFqdn
output privateEndpointName string = infrastructure.outputs.privateEndpointName
output virtualNetworkId string = infrastructure.outputs.virtualNetworkId
output testVmName string = infrastructure.outputs.testVmName
output testVmPrivateIp string = infrastructure.outputs.testVmPrivateIp
